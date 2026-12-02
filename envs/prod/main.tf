locals {
  labels = {
    project    = "jarvis"
    managed-by = "terraform"
    stack      = "prod"
  }

  # Everything the server reads lives under this prefix. The parameters
  # themselves are created by bootstrap (see docs/adr/0003 for why not here).
  ssm_prefix = "/jarvis/app"
}

data "cloudflare_zone" "this" {
  filter = {
    name = var.domain
  }
}

data "aws_caller_identity" "current" {}

module "edge" {
  source = "../../modules/cloudflare_edge"

  account_id               = data.cloudflare_zone.this.account.id
  zone_id                  = data.cloudflare_zone.this.zone_id
  domain                   = var.domain
  allowed_emails           = var.access_allowed_emails
  tunnel_secret_generation = var.tunnel_secret_generation

  # Docker publishes these on 127.0.0.1 only (docs/app-contract.md).
  app_service  = "http://127.0.0.1:7777"
  ntfy_service = "http://127.0.0.1:2586"
  site_service = "http://127.0.0.1:3100"
}

module "identity" {
  source = "../../modules/aws_vps_identity"

  name                 = "jarvis-1"
  region               = var.aws_region
  account_id           = data.aws_caller_identity.current.account_id
  ssm_prefix           = local.ssm_prefix
  allowed_source_cidrs = module.vps.source_cidrs
}

module "vps" {
  source = "../../modules/hetzner_vps"

  name           = "jarvis-1"
  server_type    = var.server_type
  keep_disk      = true # keeps the 40 GB disk: a bigger disk can never be shrunk back to cx23
  location       = var.location
  ssh_public_key = var.ssh_public_key
  aws_region     = var.aws_region
  ssm_prefix     = local.ssm_prefix
  rolesanywhere = {
    trust_anchor_arn = module.identity.trust_anchor_arn
    profile_arn      = module.identity.profile_arn
    role_arn         = module.identity.role_arn
    client_cert_pem  = module.identity.client_cert_pem
  }
  client_key_pem = module.identity.client_key_pem
  app = {
    repo         = var.app_repo
    compose_file = "deploy/compose.yaml" # paths in it resolve from deploy/ (docs/app-contract.md)
  }
  labels = local.labels
}

# Values Terraform generates, handed to the server through SSM rather than
# user_data, so they can change without a rebuild.
module "tunnel_token_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/host/tunnel_token"
  value       = module.edge.tunnel_token
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "client_cert_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/host/client_cert"
  value       = module.identity.client_cert_pem
  region      = var.aws_region
  aws_profile = var.aws_profile
}

# PC edge worker (M5, docs/adr/0006): the media bucket and the job queue. The
# identities that use them (the PC and the bridge) are a separate module.
module "media" {
  source = "../../modules/aws_media"

  account_id = data.aws_caller_identity.current.account_id
}

module "pc_queue" {
  source = "../../modules/aws_queue"
}
