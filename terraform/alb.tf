# ---------------------------------------------------------------------------
# Application Load Balancer
#  - lives in the public subnets of every AZ (cross-zone by default)
#  - only CloudFront can reach it (security group + secret header check)
#  - health-checks instances and only routes to healthy ones
# ---------------------------------------------------------------------------

# Secret header CloudFront adds to every origin request. The ALB rejects any
# request without it, so nobody can bypass CloudFront/WAF by hitting the ALB
# directly, even from another CloudFront distribution.
resource "random_password" "origin_verify" {
  length  = 40
  special = false
}

resource "aws_lb" "main" {
  name               = "${local.name}-alb"
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  drop_invalid_header_fields = true # mitigates HTTP request-smuggling tricks
  idle_timeout               = 60
  enable_deletion_protection = var.environment == "prod"

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.id
    prefix  = "alb"
    enabled = true
  }

  depends_on = [aws_s3_bucket_policy.alb_logs]
}

resource "aws_lb_target_group" "app" {
  name        = "${local.name}-tg"
  port        = var.app_port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "instance"

  # Sends each request to the instance with the fewest in-flight requests,
  # better than round-robin when some requests are slow.
  load_balancing_algorithm_type = "least_outstanding_requests"

  # How long to let in-flight requests finish before an instance is removed
  # (connection draining). Short = faster deploys; long enough for real requests.
  deregistration_delay = 30

  # Slow start must stay 0: AWS doesn't allow slow start together with the
  # least_outstanding_requests algorithm above.
  slow_start = 0

  health_check {
    path                = var.health_check_path
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  # No sticky sessions: session state lives in Redis, so any instance can
  # serve any user. That is what makes scale-in/out and deploys painless.
  stickiness {
    type    = "lb_cookie"
    enabled = false
  }
}

# Exactly one listener: HTTPS:443 when we have a domain + cert, else HTTP:80.
# (Viewer-facing HTTP->HTTPS redirect happens at CloudFront.)
resource "aws_lb_listener" "origin" {
  load_balancer_arn = aws_lb.main.arn
  port              = local.origin_port
  protocol          = local.use_custom_domain ? "HTTPS" : "HTTP"
  ssl_policy        = local.use_custom_domain ? "ELBSecurityPolicy-TLS13-1-2-2021-06" : null
  certificate_arn   = local.use_custom_domain ? var.alb_certificate_arn : null

  # CloudFront enabled: refuse by default; only requests carrying the secret
  # header (added by CloudFront) pass, via the rule below.
  # CloudFront disabled: the ALB is the entry point, so forward everything.
  default_action {
    type             = var.enable_cloudfront ? "fixed-response" : "forward"
    target_group_arn = var.enable_cloudfront ? null : aws_lb_target_group.app.arn

    dynamic "fixed_response" {
      for_each = var.enable_cloudfront ? [1] : []
      content {
        content_type = "text/plain"
        message_body = "Forbidden"
        status_code  = "403"
      }
    }
  }
}

resource "aws_lb_listener_rule" "from_cloudfront" {
  count        = var.enable_cloudfront ? 1 : 0
  listener_arn = aws_lb_listener.origin.arn
  priority     = 10

  condition {
    http_header {
      http_header_name = "X-Origin-Verify"
      values           = [random_password.origin_verify.result]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# ---------------------------------------------------------------------------
# ALB access logs -> S3 (every request: latency, status, target). Invaluable
# for finding slow endpoints during a performance investigation.
# ---------------------------------------------------------------------------
data "aws_elb_service_account" "main" {}

resource "aws_s3_bucket" "alb_logs" {
  bucket_prefix = "${local.name}-alb-logs-"
  force_destroy = var.environment != "prod"
}

resource "aws_s3_bucket_public_access_block" "alb_logs" {
  bucket                  = aws_s3_bucket.alb_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ALB log delivery only supports SSE-S3 (not KMS).
resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    id     = "expire-old-logs"
    status = "Enabled"
    filter {}
    expiration {
      days = 90
    }
  }
}

resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Older regions: the regional ELB account writes the logs.
        Sid       = "ElbAccountWrite"
        Effect    = "Allow"
        Principal = { AWS = data.aws_elb_service_account.main.arn }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.alb_logs.arn}/alb/AWSLogs/${local.account_id}/*"
      },
      {
        # Newer regions: the log-delivery service principal writes the logs.
        Sid       = "ElbServiceWrite"
        Effect    = "Allow"
        Principal = { Service = "logdelivery.elasticloadbalancing.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.alb_logs.arn}/alb/AWSLogs/${local.account_id}/*"
      },
    ]
  })
}