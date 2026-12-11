# ---------------------------------------------------------------------------
# Security groups = stateful firewalls on each network interface.
# Rule of thumb: reference other SECURITY GROUPS, not CIDR ranges, so the
# rules stay correct as instances come and go with Auto Scaling.
#
#   CloudFront --(80/443)--> ALB --(app_port)--> EC2 --(5432)--> RDS Proxy --> RDS
#                                                   \--(6379)--> ElastiCache
#
# Rules are separate resources (not inline blocks) so groups can reference
# each other without creating a dependency cycle.
# ---------------------------------------------------------------------------

# AWS-managed list of CloudFront's origin-facing IP ranges.
data "aws_ec2_managed_prefix_list" "cloudfront" {
  count = var.enable_cloudfront ? 1 : 0
  name  = "com.amazonaws.global.cloudfront.origin-facing"
}

# --- ALB ---------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name = "${local.name}-alb"
  # Kept unchanged on purpose: AWS can't edit an SG description in place, so
  # changing it would force Terraform to replace the group. The ingress rules
  # below decide who can actually connect.
  description = "ALB: accepts traffic from CloudFront only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-alb" }
}

# CloudFront enabled: only CloudFront's edge IPs can reach the ALB.
# Only ONE rule uses the prefix list: it counts as ~55 rules against the
# 60-rules-per-SG quota, so two of them would fail.
resource "aws_vpc_security_group_ingress_rule" "alb_from_cloudfront" {
  count             = var.enable_cloudfront ? 1 : 0
  security_group_id = aws_security_group.alb.id
  description       = "From CloudFront edge only"
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront[0].id
  ip_protocol       = "tcp"
  from_port         = local.origin_port
  to_port           = local.origin_port
}

# CloudFront disabled: the ALB is the public entry point. App instances stay
# private (they only accept traffic from this SG).
resource "aws_vpc_security_group_ingress_rule" "alb_public_http" {
  count             = var.enable_cloudfront ? 0 : 1
  security_group_id = aws_security_group.alb.id
  description       = "Public web traffic to the ALB"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = local.origin_port
  to_port           = local.origin_port
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "To app instances"
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
}

# --- App (EC2) ---------------------------------------------------------------
resource "aws_security_group" "app" {
  name        = "${local.name}-app"
  description = "App instances: accept traffic from the ALB only. No SSH (use SSM Session Manager)."
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-app" }
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "From ALB"
  referenced_security_group_id = aws_security_group.alb.id
  ip_protocol                  = "tcp"
  from_port                    = var.app_port
  to_port                      = var.app_port
}

# Outbound HTTPS for ECR, SSM, CloudWatch, Secrets Manager, OS packages.
resource "aws_vpc_security_group_egress_rule" "app_https_out" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS to AWS APIs and package repos (via NAT)"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "app_to_db" {
  security_group_id            = aws_security_group.app.id
  description                  = "To PostgreSQL (proxy or instance)"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "app_to_cache" {
  security_group_id            = aws_security_group.app.id
  description                  = "To Redis/Valkey"
  referenced_security_group_id = aws_security_group.cache.id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
}

# --- Database (RDS + RDS Proxy share this group) -----------------------------
resource "aws_security_group" "db" {
  name        = "${local.name}-db"
  description = "PostgreSQL: accepts traffic from app instances (and the proxy) only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-db" }
}

resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  description                  = "From app instances"
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

# RDS Proxy sits in this same SG and must reach the DB instance.
resource "aws_vpc_security_group_ingress_rule" "db_from_self" {
  security_group_id            = aws_security_group.db.id
  description                  = "From RDS Proxy (same SG)"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_vpc_security_group_egress_rule" "db_to_self" {
  security_group_id            = aws_security_group.db.id
  description                  = "RDS Proxy to DB instance"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

# --- Cache -------------------------------------------------------------------
resource "aws_security_group" "cache" {
  name        = "${local.name}-cache"
  description = "Redis/Valkey: accepts traffic from app instances only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-cache" }
}

resource "aws_vpc_security_group_ingress_rule" "cache_from_app" {
  security_group_id            = aws_security_group.cache.id
  description                  = "From app instances"
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
}