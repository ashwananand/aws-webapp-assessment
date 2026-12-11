variable "project" {
  description = "Must match `project` in the main stack (used in resource names)."
  type        = string
  default     = "webapp"
}

variable "aws_region" {
  type    = string
  default = "ap-south-1"
}

variable "budget_email" {
  description = "Where budget alerts are sent."
  type        = string
}

variable "monthly_budget_usd" {
  type    = number
  default = 20
}

variable "deploy_environment" {
  description = "Which main-stack environment (dev/prod) the CI deploy role may touch."
  type        = string
  default     = "dev"
}

variable "github_repo" {
  description = "owner/repo allowed to deploy via OIDC, e.g. \"my-user/aws-webapp\". Empty = skip CI/CD roles."
  type        = string
  default     = ""
}