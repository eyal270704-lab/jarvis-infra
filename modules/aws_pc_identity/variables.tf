variable "account_id" {
  description = "AWS account id (known at plan time, so the trust policies stay static)."
  type        = string
}

variable "ca_private_key_pem" {
  description = "Private key of the Roles Anywhere CA (module.identity). Signs the PC's CSR and the bridge's certificate."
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
  description = "The CA's CN. Both trust policies pin it as the certificate issuer."
  type        = string
}

variable "pc_csr_pem" {
  description = "The PC's certificate signing request (public). Empty until the PC has made one: the role and profile then exist, but no PC certificate is signed. The PC's private key is made on the PC (non-exportable, Windows store) and never reaches Terraform."
  type        = string
  default     = ""

  validation {
    condition     = var.pc_csr_pem == "" || startswith(trimspace(var.pc_csr_pem), "-----BEGIN CERTIFICATE REQUEST-----")
    error_message = "pc_csr_pem must be empty or a PEM certificate request (-----BEGIN CERTIFICATE REQUEST-----)."
  }
}

variable "queue_arn" {
  description = "The PC job queue (jarvis-pc-jobs)."
  type        = string
}

variable "dlq_arn" {
  description = "Its dead-letter queue. The bridge reads its counters, and may receive and delete its messages."
  type        = string
}

variable "bucket_arn" {
  description = "The media bucket."
  type        = string
}

variable "bridge_allowed_source_cidrs" {
  description = "Where the bridge's SQS and PutObject calls work from: the server's IPv4/32 and IPv6/64. S3 GetObject is exempt (presigned URLs are used from the phone). The PC role has no such pin: the laptop roams."
  type        = list(string)
}

variable "client_cert_validity_hours" {
  description = "Lifetime of the PC and bridge certificates. Renewed 30 days early (the plan then shows the certificate being replaced)."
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
