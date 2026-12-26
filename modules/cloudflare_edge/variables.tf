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

variable "ntfy_subdomain" {
  description = "Push notifications: <ntfy_subdomain>.<domain>. Not behind Access (ntfy has its own token auth)."
  type        = string
  default     = "ntfy"
}

variable "ntfy_service" {
  description = "Where the tunnel sends ntfy traffic on the server."
  type        = string
  default     = "http_status:503"
}

variable "site_subdomain" {
  description = "Tech Services landing page: <site_subdomain>.<domain>, public (no Access app)."
  type        = string
  default     = "services"
}

variable "site_service" {
  description = "Where the tunnel sends landing-page traffic on the server. Refuses until the site publishes."
  type        = string
  default     = "http_status:503"
}

variable "demo_saga_subdomain" {
  description = "Saga demo (client preview): <demo_saga_subdomain>.<domain>, behind Access."
  type        = string
  default     = "demo-saga"
}

variable "demo_saga_service" {
  description = "Where the tunnel sends Saga demo traffic on the server. Refuses until the site publishes."
  type        = string
  default     = "http_status:503"
}

variable "demo_edu_subdomain" {
  description = "Education platform demo: <demo_edu_subdomain>.<domain>, behind Access."
  type        = string
  default     = "demo-edu"
}

variable "demo_edu_service" {
  description = "Where the tunnel sends education demo traffic on the server. Refuses until the site publishes."
  type        = string
  default     = "http_status:503"
}

variable "demo_saga_emails" {
  description = "Client emails Access lets into the Saga demo host only (the owner emails are added automatically)."
  type        = list(string)
  sensitive   = true
  default     = []
}

variable "bus_staging_subdomain" {
  description = "Bus app staging copy: <bus_staging_subdomain>.<domain>, behind Access (owner only)."
  type        = string
  default     = "bus-staging"
}

variable "bus_staging_service" {
  description = "Where the tunnel sends bus staging traffic on the server. Refuses until the staging copy runs."
  type        = string
  default     = "http_status:503"
}

variable "tunnel_secret_generation" {
  description = "Bump to rotate the tunnel secret (and so the connector token)."
  type        = number
  default     = 1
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

variable "brain_subdomain" {
  description = "The brain database's API: <brain_subdomain>.<domain>, behind its own Access app."
  type        = string
  default     = "brain"
}

variable "brain_service" {
  description = "Where the tunnel sends brain API traffic on the server."
  type        = string
  default     = "http_status:503"
}

variable "access_team_name" {
  description = "Zero Trust team name (<name>.cloudflareaccess.com): cloudflared checks Access JWTs against it."
  type        = string
  sensitive   = true
}
