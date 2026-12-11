terraform {
  # 1.10+ is needed for S3-native state locking (use_lockfile = true),
  # which removes the need for a separate DynamoDB lock table.
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}