variable "domain" {
  description = "Apex domain on Cloudflare. Public by nature (it's in DNS)."
  type        = string
  default     = "eyalavraham.com"
}

variable "server_type" {
  description = "cx23: 2 vCPU / 4 GB / 40 GB x86, $6.49/mo. Next size up: cx33 (4 / 8 / 80, $9.99)."
  type        = string
  default     = "cx23"
}

variable "location" {
  type    = string
  default = "fsn1"
}

variable "ssh_public_key" {
  description = "Admin public key (public by design)."
  type        = string
  default     = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIC2c9ktEvIeEbnP8thRMcfbnJE4KNslfJ+0LRrnDTsfc eyal-laptop"
}

variable "access_allowed_emails" {
  description = "Who Cloudflare Access lets in. Personal data, so it stays out of this public repo: TF_VAR_access_allowed_emails (a GitHub secret in CI, terraform.tfvars locally)."
  type        = list(string)
  sensitive   = true
}

variable "aws_region" {
  type    = string
  default = "eu-central-1"
}

variable "aws_profile" {
  description = "Local AWS CLI profile (IAM Identity Center). Null in CI."
  type        = string
  default     = null
}

variable "app_repo" {
  description = "The app the server pulls (SSH, with the deploy key from SSM)."
  type        = string
  default     = "git@github.com:eyal270704-lab/jarvis-brain.git"
}

variable "tunnel_secret_generation" {
  description = "Bump to rotate the tunnel secret. 2 = rotated in M2, once the token left user_data."
  type        = number
  default     = 2
}
