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

variable "github_sub_prefix" {
  description = "OIDC sub prefix of the only repo allowed to assume the CI roles. This repo uses GitHub's immutable subject format, owner@owner_id/repo@repo_id: if the repo is ever deleted and someone re-creates the same name, the new repo gets a new id and can't match. Check: gh api repos/<owner>/<repo>/actions/oidc/customization/sub"
  type        = string
  default     = "repo:eyal270704-lab@233341997/jarvis-infra@1475795913"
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
