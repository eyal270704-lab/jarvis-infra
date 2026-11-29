variable "name" {
  description = "Full parameter name. It must already exist (bootstrap creates it as a placeholder)."
  type        = string
}

variable "value" {
  type      = string
  sensitive = true
}

variable "region" {
  type = string
}

variable "aws_profile" {
  description = "Local runs only; null in CI, where credentials come from OIDC."
  type        = string
  default     = null
}
