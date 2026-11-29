variable "name" {
  description = "Server name (also the hostname)."
  type        = string
}

variable "server_type" {
  description = "Hetzner server type. cx23 = 2 vCPU / 4 GB / 40 GB, x86."
  type        = string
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

variable "tunnel_token" {
  description = "cloudflared connector token. Rendered into cloud-init only."
  type        = string
  sensitive   = true
}

variable "labels" {
  description = "Labels on every Hetzner resource."
  type        = map(string)
  default     = {}
}
