provider "aws" {
  region = var.aws_region

  # Every resource gets these tags automatically -> cost allocation + ownership.
  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

# CloudFront is a global service: its WAF Web ACL and its ACM certificate
# MUST live in us-east-1, whatever region the rest of the stack uses.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name       = "${var.project}-${var.environment}"
  azs        = slice(data.aws_availability_zones.available.names, 0, var.az_count)
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.name

  # When a domain is supplied we use HTTPS end-to-end (viewer -> CloudFront -> ALB).
  use_custom_domain = var.domain_name != ""
  origin_port       = local.use_custom_domain ? 443 : 80
}