variable "region" {
  description = "AWS region for everything Jarvis runs in AWS."
  type        = string
  default     = "eu-central-1"
}

variable "aws_profile" {
  description = "Local AWS CLI profile (IAM Identity Center). Null in CI, where OIDC credentials come from the environment."
  type        = string
  default     = null
}

variable "github_repo" {
  description = "owner/name of this repo; the only repo allowed to assume the CI roles."
  type        = string
  default     = "eyal270704-lab/jarvis-infra"
}

variable "budget_email" {
  description = "Where budget alerts go. Set it in terraform.tfvars (git-ignored), never in code."
  type        = string
  sensitive   = true
}

variable "budget_limits_usd" {
  description = "Monthly cost budgets. Each one alerts at 80% forecast and 100% actual."
  type        = map(number)
  default = {
    "jarvis-3usd"  = 3
    "jarvis-6usd"  = 6
    "jarvis-10usd" = 10
  }
}
