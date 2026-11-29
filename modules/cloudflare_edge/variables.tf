variable "account_id" {
  description = "Cloudflare account that owns the tunnel and the Access apps."
  type        = string
}

variable "zone_id" {
  description = "Zone the hostnames live in."
  type        = string
}

variable "domain" {
  description = "Apex domain, e.g. example.com."
  type        = string
}

variable "tunnel_name" {
  type    = string
  default = "jarvis"
}

variable "app_subdomain" {
  description = "The web app: <app_subdomain>.<domain>."
  type        = string
  default     = "jarvis"
}

variable "ssh_subdomain" {
  description = "Admin SSH through the tunnel: <ssh_subdomain>.<domain>."
  type        = string
  default     = "ssh"
}

variable "app_service" {
  description = "Where the tunnel sends app traffic on the server. hello_world is cloudflared's built-in test page (M1)."
  type        = string
  default     = "hello_world"
}

variable "allowed_emails" {
  description = "The only identities Access lets in."
  type        = list(string)
  sensitive   = true
}

variable "session_duration" {
  description = "How long an Access login lasts before it asks again."
  type        = string
  default     = "24h"
}
