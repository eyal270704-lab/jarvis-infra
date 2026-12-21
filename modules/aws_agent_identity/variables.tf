variable "region" {
  description = "AWS region of Roles Anywhere, the models, AgentCore and the vector index."
  type        = string

  validation {
    condition     = var.region == "eu-central-1"
    error_message = "The model destination regions in this module are those of the EU profiles called from eu-central-1."
  }
}

variable "account_id" {
  description = "AWS account id (known at plan time, so the trust policy stays static)."
  type        = string
}

variable "ca_private_key_pem" {
  description = "Private key of the Roles Anywhere CA (module.identity). Signs the agent bridge's certificate."
  type        = string
  sensitive   = true
}

variable "ca_cert_pem" {
  description = "Certificate of that CA (public)."
  type        = string
}

variable "trust_anchor_arns" {
  description = "Exact ARNs of the Roles Anywhere trust anchors (module.identity): the old one, plus the offline CA's once it exists (M9 9.2, docs/adr/0008). Pinned as aws:SourceArn in the trust policy; known from state once the anchors exist."
  type        = list(string)

  validation {
    condition     = length(var.trust_anchor_arns) >= 1 && length(var.trust_anchor_arns) <= 2 && alltrue([for a in var.trust_anchor_arns : can(regex("^arn:aws:rolesanywhere:[a-z0-9-]+:[0-9]{12}:trust-anchor/[0-9a-f-]{36}$", a))])
    error_message = "trust_anchor_arns must be one or two exact trust anchor ARNs, no wildcard."
  }
}

variable "ca_common_name" {
  description = "The CA's CN. The trust policy pins it as the certificate issuer."
  type        = string
}

variable "allowed_source_cidrs" {
  description = "The server's IPv4/32 and IPv6/64. Every call from this identity is denied from anywhere else."
  type        = list(string)
}

variable "vector_bucket_name" {
  description = "The semantic-search vector bucket. The index ARN is built from the names, so the policy is known at plan time and the Bedrock scope check can read it."
  type        = string
}

variable "vector_index_name" {
  description = "The semantic-search index. This identity reads and writes it."
  type        = string
}

variable "runtime_enabled" {
  description = "True once the runtime exists. Separate from runtime_arn because the ARN is unknown at plan time and a statement can't be switched on an unknown value."
  type        = bool
  default     = false
}

variable "runtime_arn" {
  description = "The researcher's AgentCore Runtime. Used only when runtime_enabled."
  type        = string
  default     = null
}

variable "client_cert_validity_hours" {
  description = "Lifetime of the certificate. Renewed 30 days early (the plan then shows it replaced)."
  type        = number
  default     = 4320 # 180 days (M9 9.3, Q-401)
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
