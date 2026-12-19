variable "name" {
  description = "Server name. Becomes the client certificate's CN and is pinned in the role's trust policy."
  type        = string
}

variable "region" {
  description = "AWS region of the parameters and of Roles Anywhere."
  type        = string
}

variable "account_id" {
  description = "AWS account id (known at plan time, so the trust policy stays static)."
  type        = string
}

variable "ssm_prefix" {
  description = "The only parameter path the server may read, without a trailing slash."
  type        = string
  default     = "/jarvis/app"

  validation {
    condition     = can(regex("^/[a-z0-9_/-]*[a-z0-9_-]$", var.ssm_prefix))
    error_message = "ssm_prefix must start with / and must not end with /."
  }
}

variable "allowed_source_cidrs" {
  description = "Where the server's AWS credentials work from: its own IPv4/32 and IPv6/64. Anywhere else every call is denied."
  type        = list(string)
}

variable "client_cert_validity_hours" {
  description = "Client certificate lifetime. Renewed automatically (see early renewal) and delivered to the server through SSM."
  type        = number
  default     = 4320 # 180 days (M9 9.3, Q-401)
}

variable "offline_ca_cert_pem" {
  description = "M9 9.2 (docs/adr/0008): the CERTIFICATE (public PEM, never a key) of the offline CA, made on the laptop with CN jarvis-rolesanywhere-ca. Empty = no second trust anchor, so a plan with this empty changes nothing. When set, a second anchor is created next to the old one and both stay enabled until the cleanup PR."
  type        = string
  default     = ""

  validation {
    condition     = var.offline_ca_cert_pem == "" || (startswith(trimspace(var.offline_ca_cert_pem), "-----BEGIN CERTIFICATE-----") && !strcontains(var.offline_ca_cert_pem, "PRIVATE KEY"))
    error_message = "offline_ca_cert_pem must be empty or a PEM certificate (-----BEGIN CERTIFICATE-----), never a key."
  }
}

variable "offline_crl_pem" {
  description = "M9 9.3: the certificate revocation list (public PEM) signed by the offline CA, made with scripts/make-crl.sh. Empty = no CRL. Needs offline_ca_cert_pem. Roles Anywhere reads the list once when it is imported and ignores nextUpdate, so each new CRL is a re-apply of this variable."
  type        = string
  default     = ""

  validation {
    condition     = var.offline_crl_pem == "" || (startswith(trimspace(var.offline_crl_pem), "-----BEGIN X509 CRL-----") && !strcontains(var.offline_crl_pem, "PRIVATE KEY"))
    error_message = "offline_crl_pem must be empty or a PEM CRL (-----BEGIN X509 CRL-----), never a key."
  }
}

variable "drill_enabled" {
  description = "M9 9.7 compromise drill: true creates a role with NO permissions and a profile that trusts only CN jarvis-drill. Set it for the drill, then back to false."
  type        = bool
  default     = false
}
