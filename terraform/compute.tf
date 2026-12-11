# ---------------------------------------------------------------------------
# App tier: Docker container on EC2, managed by an Auto Scaling Group.
#
# Deploy model ("immutable instances"):
#   CI builds image -> pushes to ECR with the git SHA as tag
#   -> writes the tag to an SSM parameter -> starts an ASG instance refresh.
#   New instances read the tag at boot (user_data) and run that image.
#   No SSH, no in-place changes, so every instance is identical and replaceable.
# ---------------------------------------------------------------------------

# --- Container registry -------------------------------------------------------
resource "aws_ecr_repository" "app" {
  name                 = local.name
  image_tag_mutability = "IMMUTABLE" # a tag always means the same image -> safe rollbacks
  force_delete         = var.environment != "prod"

  image_scanning_configuration {
    scan_on_push = true # CVE scan every image
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 30 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 30
      }
      action = { type = "expire" }
    }]
  })
}

# Which image version should instances run? Written by CI, read at boot.
resource "aws_ssm_parameter" "image_tag" {
  name  = "/${local.name}/app/image_tag"
  type  = "String"
  value = "initial"

  lifecycle {
    ignore_changes = [value] # CI owns this value after creation
  }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/app/${local.name}"
  retention_in_days = var.log_retention_days
}

# --- IAM: what the instances are allowed to do (least privilege) -------------
resource "aws_iam_role" "app" {
  name = "${local.name}-app-instance"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Session Manager shell access -> no SSH keys, no port 22, every session audited.
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Push memory/disk metrics and container logs to CloudWatch.
resource "aws_iam_role_policy_attachment" "cw_agent" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_role_policy_attachment" "ecr_read" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_role_policy" "app_runtime" {
  name = "app-runtime"
  role = aws_iam_role.app.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ReadImageTag"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = aws_ssm_parameter.image_tag.arn
      },
      {
        Sid      = "ReadDbCredentials"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = aws_db_instance.primary.master_user_secret[0].secret_arn
      },
      {
        Sid      = "ReadWriteStaticAssets"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${aws_s3_bucket.static.arn}/*"
      },
    ]
  })
}

resource "aws_iam_instance_profile" "app" {
  name = "${local.name}-app"
  role = aws_iam_role.app.name
}

# --- AMI: latest Amazon Linux 2023 (published by AWS in SSM) ------------------
# Graviton types (t4g, m7g, c7g...) need the arm64 AMI.
# Note: when AWS publishes a new AMI, the next `terraform apply` creates a new
# launch template version and rolls the fleet -> automatic OS patching.
locals {
  is_arm = can(regex("^[a-z]+[0-9]+g", var.instance_type))
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-${local.is_arm ? "arm64" : "x86_64"}"
}

# --- Launch template: the blueprint for every instance ------------------------
resource "aws_launch_template" "app" {
  name_prefix            = "${local.name}-app-"
  image_id               = data.aws_ssm_parameter.al2023.insecure_value
  instance_type          = var.instance_type
  vpc_security_group_ids = [aws_security_group.app.id]
  update_default_version = true

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  user_data = base64encode(templatefile("${path.module}/user_data.sh.tftpl", {
    region          = local.region
    environment     = var.environment
    ecr_registry    = "${local.account_id}.dkr.ecr.${local.region}.amazonaws.com"
    ecr_repo_url    = aws_ecr_repository.app.repository_url
    image_tag_param = aws_ssm_parameter.image_tag.name
    app_port        = var.app_port
    log_group       = aws_cloudwatch_log_group.app.name
    db_host         = local.db_write_endpoint
    db_reader_hosts = join(",", local.db_read_endpoints)
    db_name         = aws_db_instance.primary.db_name
    db_secret_arn   = aws_db_instance.primary.master_user_secret[0].secret_arn
    redis_host      = aws_elasticache_replication_group.main.primary_endpoint_address
    static_bucket   = aws_s3_bucket.static.id
  }))

  # IMDSv2 only (blocks SSRF-style credential theft). Hop limit 2 so the
  # container (one network hop away) can still read instance credentials.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  monitoring {
    enabled = true # 1-minute EC2 metrics -> faster scaling reactions
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  # Burstable (t3/t4g) instances: "unlimited" means the instance is never
  # throttled to its baseline when credits run out (you pay for surplus instead).
  dynamic "credit_specification" {
    for_each = startswith(var.instance_type, "t") ? [1] : []
    content {
      cpu_credits = "unlimited"
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${local.name}-app" }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${local.name}-app" }
  }
}

# --- Auto Scaling Group ---------------------------------------------------------
resource "aws_autoscaling_group" "app" {
  name                = "${local.name}-app"
  vpc_zone_identifier = aws_subnet.app[*].id # spread across all AZs
  target_group_arns   = [aws_lb_target_group.app.arn]

  min_size         = var.asg_min_size
  max_size         = var.asg_max_size
  desired_capacity = var.asg_desired_capacity

  # "ELB" = replace instances the ALB considers unhealthy, not just ones whose
  # VM died. Catches a hung app on a running VM.
  health_check_type         = "ELB"
  health_check_grace_period = 180
  default_instance_warmup   = 120 # don't count a booting instance's metrics yet

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  # Any launch template change (new AMI, instance type...) rolls the fleet
  # with ZERO capacity loss: launch new -> wait healthy -> then terminate old.
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 100
      max_healthy_percentage = 200
      instance_warmup        = 120
    }
  }

  enabled_metrics = [
    "GroupDesiredCapacity", "GroupInServiceInstances", "GroupPendingInstances",
    "GroupTerminatingInstances", "GroupMinSize", "GroupMaxSize",
  ]

  tag {
    key                 = "Name"
    value               = "${local.name}-app"
    propagate_at_launch = true
  }

  lifecycle {
    # Auto Scaling changes desired_capacity at runtime. Without this, every
    # `terraform apply` would reset it to 2 -> mid-peak scale-in. Classic bug.
    ignore_changes = [desired_capacity]
  }
}

# --- Scaling policies -----------------------------------------------------------
# Two target-tracking policies. The ASG scales OUT when EITHER wants more
# capacity, and scales IN only when BOTH agree -> scale out fast, scale in safely.

resource "aws_autoscaling_policy" "cpu" {
  name                   = "cpu-target-tracking"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    # 50% leaves headroom to absorb a spike while new instances boot (~2-3 min).
    target_value = var.cpu_target_percent
  }
}

resource "aws_autoscaling_policy" "requests" {
  name                   = "alb-requests-per-target"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.main.arn_suffix}/${aws_lb_target_group.app.arn_suffix}"
    }
    # Requests per instance per minute. Leading indicator: reacts to traffic
    # before CPU has climbed. Set from load-test results.
    target_value = var.requests_per_target_per_minute
  }
}