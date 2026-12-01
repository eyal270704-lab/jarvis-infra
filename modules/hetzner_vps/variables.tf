variable "name" {
  description = "Server name (also the hostname)."
  type        = string
}

variable "server_type" {
  description = "Hetzner server type. cx23 = 2 vCPU / 4 GB / 40 GB, x86."
  type        = string
}

variable "keep_disk" {
  description = "On a server_type change, keep the current disk size. false grows the disk and makes the change one-way (no downgrade to a smaller type)."
  type        = bool
  default     = true
}

variable "location" {
  description = "Hetzner location (fsn1, nbg1, hel1)."
  type        = string
}

variable "image" {
  description = "OS image."
  type        = string
  default     = "ubuntu-24.04"
}

variable "admin_user" {
  description = "The only login user. Root login is off."
  type        = string
  default     = "jarvis"
}

variable "ssh_public_key" {
  description = "Public key for admin_user. Public by design; the private key never leaves the laptop."
  type        = string
}

variable "aws_region" {
  description = "Region of the SSM parameters and of Roles Anywhere."
  type        = string
}

variable "rolesanywhere" {
  description = "The server's AWS identity (modules/aws_vps_identity). All public."
  type = object({
    trust_anchor_arn = string
    profile_arn      = string
    role_arn         = string
    client_cert_pem  = string
  })
}

variable "client_key_pem" {
  description = "Roles Anywhere client key. Rendered into cloud-init only; useless off this server's IPs."
  type        = string
  sensitive   = true
}

variable "signing_helper" {
  description = "aws_signing_helper release and the SHA-256 of its Linux x86_64 binary (https://docs.aws.amazon.com/rolesanywhere/latest/userguide/credential-helper.html)."
  type = object({
    version = string
    sha256  = string
  })
  default = {
    version = "1.7.0"
    sha256  = "e932f029b73f97523c1dea2e78e9543d9e2753c387c4c46e77be8c1d9424db0f"
  }
}

variable "ssm_prefix" {
  description = "Where the server's secrets live in SSM (layout: docs/app-contract.md)."
  type        = string
  default     = "/jarvis/app"
}

variable "app" {
  description = "The app the server pulls and runs (docs/app-contract.md). watch_paths: changes elsewhere in the repo (the vault) don't redeploy."
  type = object({
    repo         = string
    branch       = optional(string, "main")
    dir          = optional(string, "/srv/jarvis-brain")
    compose_file = optional(string, "deploy/compose.yaml")
    watch_paths  = optional(list(string), ["deploy", "dashboard", "scripts"])
    uid          = optional(number, 10001)
    gid          = optional(number, 10001)
  })
}

variable "labels" {
  description = "Labels on every Hetzner resource."
  type        = map(string)
  default     = {}
}
