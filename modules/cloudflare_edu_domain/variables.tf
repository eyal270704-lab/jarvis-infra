variable "account_id" {
  description = "Cloudflare account that holds the zone."
  type        = string
}

variable "zone_id" {
  description = "Cloudflare zone of the domain."
  type        = string
}

variable "hostname" {
  description = "Host name students type."
  type        = string
}

variable "origin_host" {
  description = "The service's run.app host name."
  type        = string
}
