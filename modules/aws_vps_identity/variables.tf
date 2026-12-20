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
  default     = 8760 # 1 year
}

variable "cert_key_type" {
  description = "Key type of the certificate keys this module makes. ECDSA_P256 is today's; changing it replaces the keys and certs (a rotation, see docs/runbooks/post-quantum-host.md). The tls provider has no ML-DSA yet; adding it later is one entry in the map in main.tf."
  type        = string
  default     = "ECDSA_P256"

  validation {
    condition     = contains(["ECDSA_P256", "ECDSA_P384"], var.cert_key_type)
    error_message = "cert_key_type must be ECDSA_P256 or ECDSA_P384 (the types Roles Anywhere and the tls provider both accept today)."
  }
}
