# ---------------------------------------------------------------------------
# General
# ---------------------------------------------------------------------------
variable "project" {
  description = "Short project name, used as a prefix for all resources."
  type        = string
  default     = "webapp"
}

variable "environment" {
  description = "Environment name (dev, staging, prod)."
  type        = string
}

variable "aws_region" {
  description = "Primary region. Pick the one closest to most users."
  type        = string
  default     = "ap-south-1"
}

# ---------------------------------------------------------------------------
# Network
# ---------------------------------------------------------------------------
variable "vpc_cidr" {
  description = "VPC CIDR. A /16 gives room for many /24 subnets."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of Availability Zones (min 2 for ALB + RDS Multi-AZ)."
  type        = number
  default     = 2

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3."
  }
}

variable "single_nat_gateway" {
  description = "true = one NAT for all AZs (cheap, dev). false = one NAT per AZ (HA, prod)."
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# Domain / TLS (optional). Leave empty to use the default CloudFront domain.
# ---------------------------------------------------------------------------
variable "domain_name" {
  description = "Public hostname, e.g. app.example.com. Empty = use *.cloudfront.net."
  type        = string
  default     = ""
}

variable "route53_zone_id" {
  description = "Hosted zone for domain_name (required when domain_name is set)."
  type        = string
  default     = ""
}

variable "alb_certificate_arn" {
  description = "ACM cert in the stack's region covering origin.<domain_name>."
  type        = string
  default     = ""
}

variable "cloudfront_certificate_arn" {
  description = "ACM cert in us-east-1 covering domain_name (CloudFront requirement)."
  type        = string
  default     = ""
}

# ---------------------------------------------------------------------------
# Compute
# ---------------------------------------------------------------------------
variable "instance_type" {
  description = "EC2 instance type for the app tier."
  type        = string
  default     = "t3.medium"
}

variable "asg_min_size" {
  description = "Never fewer than this. 2 = one per AZ = survives an AZ failure."
  type        = number
  default     = 2
}

variable "asg_desired_capacity" {
  description = "Starting capacity. Auto Scaling owns it after creation."
  type        = number
  default     = 2
}

variable "asg_max_size" {
  description = "Upper bound for scale-out (cost guard-rail)."
  type        = number
  default     = 10
}

variable "cpu_target_percent" {
  description = "Target-tracking goal for average CPU across the ASG."
  type        = number
  default     = 50
}

variable "requests_per_target_per_minute" {
  description = "Target-tracking goal for ALB requests per instance per minute. Tune after load testing."
  type        = number
  default     = 3000
}

variable "app_port" {
  description = "Port the application container listens on."
  type        = number
  default     = 8080
}

variable "health_check_path" {
  description = "HTTP path the ALB polls. Should check the app AND its dependencies lightly."
  type        = string
  default     = "/health"
}

# ---------------------------------------------------------------------------
# Database
# ---------------------------------------------------------------------------
variable "db_instance_class" {
  description = "RDS instance class for the primary."
  type        = string
  default     = "db.m6g.large"
}

variable "db_engine_version" {
  description = "PostgreSQL major version."
  type        = string
  default     = "17"
}

variable "db_allocated_storage" {
  description = "Initial gp3 storage in GB."
  type        = number
  default     = 50
}

variable "db_max_allocated_storage" {
  description = "Storage autoscaling ceiling in GB."
  type        = number
  default     = 500
}

variable "db_multi_az" {
  description = "Synchronous standby in a second AZ with automatic failover."
  type        = bool
  default     = true
}

variable "db_read_replica_count" {
  description = "Read replicas for offloading SELECT traffic (0 at launch, 1-2 at 500-1000 users)."
  type        = number
  default     = 0
}

variable "db_replica_instance_class" {
  description = "Instance class for read replicas."
  type        = string
  default     = "db.m6g.large"
}

variable "enable_rds_proxy" {
  description = "Pool and multiplex DB connections from many app instances."
  type        = bool
  default     = true
}

variable "db_backup_retention_days" {
  description = "Automated backup retention (point-in-time recovery window)."
  type        = number
  default     = 7
}

variable "db_deletion_protection" {
  description = "Prevents accidental deletion of the DB."
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# Cache
# ---------------------------------------------------------------------------
variable "cache_node_type" {
  description = "ElastiCache node type."
  type        = string
  default     = "cache.t4g.small"
}

variable "cache_replicas" {
  description = "Total nodes in the replication group (1 primary + N-1 replicas). >= 2 for Multi-AZ failover."
  type        = number
  default     = 2
}

# ---------------------------------------------------------------------------
# Edge / security / monitoring
# ---------------------------------------------------------------------------
variable "enable_cloudfront" {
  description = "Whether to create a CloudFront distribution."
  type        = bool
  default     = false
}


variable "enable_waf" {
  description = "Attach AWS WAF (managed rules + rate limiting) to CloudFront."
  type        = bool
  default     = true
}

variable "waf_rate_limit_per_5min" {
  description = "Max requests from a single IP per 5 minutes before WAF blocks it."
  type        = number
  default     = 2000
}

variable "cloudfront_price_class" {
  description = "PriceClass_100 (NA/EU), PriceClass_200 (+Asia/ME/Africa), PriceClass_All."
  type        = string
  default     = "PriceClass_200"
}

variable "alarm_email" {
  description = "Email address subscribed to the alarm SNS topic. Empty = no subscription."
  type        = string
  default     = ""
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention."
  type        = number
  default     = 30
}