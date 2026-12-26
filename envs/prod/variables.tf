variable "domain" {
  description = "Apex domain on Cloudflare. Public by nature (it's in DNS)."
  type        = string
  default     = "eyalavraham.com"
}

variable "server_type" {
  description = "cx33: 4 vCPU / 8 GB, $9.99/mo (M4). The disk stays 40 GB (keep_disk), so cx23 ($6.49) remains a rollback."
  type        = string
  default     = "cx33"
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

variable "demo_saga_emails" {
  description = "Client emails for the Saga demo host only. Personal data, kept out of this public repo: TF_VAR_demo_saga_emails (GitHub secret DEMO_SAGA_EMAILS in CI, terraform.tfvars locally)."
  type        = list(string)
  sensitive   = true
  default     = []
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

variable "pc_csr_pem" {
  description = "The PC's Roles Anywhere certificate request (public), made on the laptop: key non-exportable in the Windows store, so the private key never reaches Terraform. Repo variable PC_CSR_PEM in CI (TF_VAR_pc_csr_pem), terraform.tfvars locally. Empty = no PC certificate is signed yet."
  type        = string
  default     = ""
}

variable "offline_ca_cert_pem" {
  description = "M9 9.2 (docs/adr/0008): certificate (public PEM) of the offline CA, CN jarvis-rolesanywhere-ca, made on the laptop. Repo variable OFFLINE_CA_CERT_PEM in CI (TF_VAR_offline_ca_cert_pem), terraform.tfvars locally. Empty = no second trust anchor (a merge with this empty is a no-op)."
  type        = string
  default     = ""
}

variable "drill_enabled" {
  description = "M9 9.7 drill: true creates a no-permission role and profile for CN jarvis-drill. Repo variable DRILL_ENABLED (TF_VAR_drill_enabled). Back to false after the drill."
  type        = bool
  default     = false
}

variable "offline_leaf_certs_pem" {
  description = "Leaf certificates signed offline by scripts/sign-csr.sh, by CN (jarvis-1, jarvis-pcbridge, jarvis-pc, jarvis-agent). Public. Terraform signs nothing for them: it only checks the shape and echoes them in an output, so the hosts get them from there. Keys are made on each host. Empty map = none yet."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for cn, pem in var.offline_leaf_certs_pem : contains(["jarvis-1", "jarvis-pcbridge", "jarvis-pc", "jarvis-agent"], cn) && startswith(trimspace(pem), "-----BEGIN CERTIFICATE-----") && !strcontains(pem, "PRIVATE KEY")])
    error_message = "offline_leaf_certs_pem: keys must be jarvis-1, jarvis-pcbridge, jarvis-pc or jarvis-agent; values must be PEM certificates, never keys."
  }
}

variable "agent_package_key" {
  description = "Key (in the package bucket) of the researcher's code zip, uploaded by the owner once the app has built it. Repo variable AGENT_PACKAGE_KEY in CI (TF_VAR_agent_package_key), terraform.tfvars locally. Empty = the AgentCore Runtime is not created yet; the gateway, the identity and the index are."
  type        = string
  default     = ""
}

variable "agent_package_version_id" {
  description = "S3 version id of that zip. Repo variable AGENT_PACKAGE_VERSION_ID in CI. Empty = the latest version at create time."
  type        = string
  default     = ""
}

variable "watchdog_alert_email" {
  description = "Backup address for the watchdog's SNS email subscription (M8). Personal data: TF_VAR_watchdog_alert_email (a GitHub secret in CI). Empty = no email subscription."
  type        = string
  default     = ""
}

variable "identity_extra_source_ips" {
  description = "Extra exact addresses (IPv4 or IPv6) the server may call AWS from, on top of its IPv4 and IPv6 ::1. Used by the M9 identity alarm; fill from the lookup-events check."
  type        = list(string)
  default     = []
}

variable "access_team_name" {
  description = "Cloudflare Zero Trust team name. Repo secret ACCESS_TEAM_NAME."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.access_team_name))
    error_message = "Set the repo secret ACCESS_TEAM_NAME to the team name alone (no .cloudflareaccess.com)."
  }
}
