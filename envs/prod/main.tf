locals {
  labels = {
    project    = "jarvis"
    managed-by = "terraform"
    stack      = "prod"
  }
}

data "cloudflare_zone" "this" {
  filter = {
    name = var.domain
  }
}

module "edge" {
  source = "../../modules/cloudflare_edge"

  account_id     = data.cloudflare_zone.this.account.id
  zone_id        = data.cloudflare_zone.this.zone_id
  domain         = var.domain
  allowed_emails = var.access_allowed_emails
}

module "vps" {
  source = "../../modules/hetzner_vps"

  name           = "jarvis-1"
  server_type    = var.server_type
  location       = var.location
  ssh_public_key = var.ssh_public_key
  tunnel_token   = module.edge.tunnel_token
  labels         = local.labels
}
