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
  demo_saga_emails         = var.demo_saga_emails
  tunnel_secret_generation = var.tunnel_secret_generation

  # Docker publishes these on 127.0.0.1 only (docs/app-contract.md).
  app_service         = "http://127.0.0.1:7777"
  ntfy_service        = "http://127.0.0.1:2586"
  site_service        = "http://127.0.0.1:3100"
  demo_saga_service   = "http://127.0.0.1:3101"
  demo_edu_service    = "http://127.0.0.1:3103"
  bus_staging_service = "http://127.0.0.1:3102"
  brain_service       = "http://127.0.0.1:7791"
  access_team_name    = var.access_team_name
}

module "identity" {
  source = "../../modules/aws_vps_identity"

  name                 = "jarvis-1"
  region               = var.aws_region
  account_id           = data.aws_caller_identity.current.account_id
  ssm_prefix           = local.ssm_prefix
  allowed_source_cidrs = module.vps.source_cidrs

  offline_ca_cert_pem = var.offline_ca_cert_pem # M9 9.2: empty = no second anchor
  drill_enabled       = var.drill_enabled       # M9 9.7: false = no drill role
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

  sender_role_arns   = [module.pc_identity.bridge_role_arn]
  consumer_role_arns = [module.pc_identity.pc_role_arn]
}

# One CA (module.identity), two more certificates: the PC's (signed from its CSR)
# and the bridge's (key made here, handed to the server through SSM).
module "pc_identity" {
  source = "../../modules/aws_pc_identity"

  account_id                  = data.aws_caller_identity.current.account_id
  ca_private_key_pem          = module.identity.ca_private_key_pem
  ca_cert_pem                 = module.identity.ca_cert_pem
  ca_common_name              = module.identity.ca_common_name
  trust_anchor_arns           = compact([module.identity.trust_anchor_arn, module.identity.offline_trust_anchor_arn])
  pc_csr_pem                  = var.pc_csr_pem
  queue_arn                   = module.pc_queue.queue_arn
  dlq_arn                     = module.pc_queue.dlq_arn
  bucket_arn                  = module.media.bucket_arn
  bridge_allowed_source_cidrs = module.vps.source_cidrs
}

# The pcbridge env group (env/pcbridge/*: one file on the server, seen only by
# that container). Bootstrap created the names; these are written here, the same
# way as host/tunnel_token. PC_BRIDGE (the on/off switch) is set by hand.

module "pcbridge_cert_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/pcbridge/BRIDGE_CERT_B64"
  value       = module.pc_identity.bridge_cert_b64
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "pcbridge_key_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/pcbridge/BRIDGE_KEY_B64"
  value       = module.pc_identity.bridge_key_b64
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "pcbridge_queue_url_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/pcbridge/PC_QUEUE_URL"
  value       = module.pc_queue.queue_url
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "pcbridge_bucket_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/pcbridge/PC_MEDIA_BUCKET"
  value       = module.media.bucket_name
  region      = var.aws_region
  aws_profile = var.aws_profile
}

# What aws_signing_helper needs next to the certificate. Not secret, but the trust
# anchor and profile ARNs carry random ids, so they can't be written down ahead
# of the apply (docs/adr/0006 lists them with the others).

module "pcbridge_anchor_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/pcbridge/BRIDGE_ANCHOR_ARN"
  value       = module.identity.trust_anchor_arn
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "pcbridge_profile_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/pcbridge/BRIDGE_PROFILE_ARN"
  value       = module.pc_identity.bridge_profile_arn
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "pcbridge_role_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/pcbridge/BRIDGE_ROLE_ARN"
  value       = module.pc_identity.bridge_role_arn
  region      = var.aws_region
  aws_profile = var.aws_profile
}

# M6 router eval: Bedrock InvokeModel (Nova only) for the server's role and the
# PC's. On the server the key behind that role is the host's (root only): no
# container can use this grant until a later change gives one a way to.
module "bedrock" {
  source = "../../modules/aws_bedrock_invoke"

  region     = var.aws_region
  account_id = data.aws_caller_identity.current.account_id
  role_names = {
    vps = module.identity.role_name
    pc  = module.pc_identity.pc_role_name
  }
}

# M7 stages 7.4 and 7.5 (docs/adr/0007): the vault's semantic-search index, the
# AgentCore researcher, and the one identity that may use them. Spend is capped in
# the app; the budget alert is in bootstrap and only warns.
module "vectors" {
  source = "../../modules/aws_s3_vectors"
}

module "agentcore" {
  source = "../../modules/aws_agentcore"

  region                   = var.aws_region
  account_id               = data.aws_caller_identity.current.account_id
  vector_bucket_name       = module.vectors.bucket_name
  vector_index_name        = module.vectors.index_name
  agent_package_key        = var.agent_package_key
  agent_package_version_id = var.agent_package_version_id
}

# One more certificate under the same CA, for the agentbridge container. Pinned like
# the server's role: nothing it holds works off the server's IPs.
module "agent_identity" {
  source = "../../modules/aws_agent_identity"

  region               = var.aws_region
  account_id           = data.aws_caller_identity.current.account_id
  ca_private_key_pem   = module.identity.ca_private_key_pem
  ca_cert_pem          = module.identity.ca_cert_pem
  ca_common_name       = module.identity.ca_common_name
  trust_anchor_arns    = compact([module.identity.trust_anchor_arn, module.identity.offline_trust_anchor_arn])
  allowed_source_cidrs = module.vps.source_cidrs
  vector_bucket_name   = module.vectors.bucket_name
  vector_index_name    = module.vectors.index_name
  runtime_enabled      = var.agent_package_key != ""
  runtime_arn          = module.agentcore.runtime_arn
}

# The agent env group (env/agent/*: one file on the server, seen only by the
# agentbridge container). Bootstrap created the names; these are written here, as for
# pcbridge. AGENT_BRIDGE (the on/off switch) is set by hand.

module "agent_cert_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_CERT_B64"
  value       = module.agent_identity.cert_b64
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "agent_key_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_KEY_B64"
  value       = module.agent_identity.key_b64
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "agent_anchor_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_ANCHOR_ARN"
  value       = module.identity.trust_anchor_arn
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "agent_profile_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_PROFILE_ARN"
  value       = module.agent_identity.profile_arn
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "agent_role_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_ROLE_ARN"
  value       = module.agent_identity.role_arn
  region      = var.aws_region
  aws_profile = var.aws_profile
}

# Until the app's code zip is named (AGENT_PACKAGE_KEY) there is no runtime: the
# parameter keeps a placeholder, which the server reads as "unset".
module "agent_runtime_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_RUNTIME_ARN"
  value       = coalesce(module.agentcore.runtime_arn, "placeholder: no runtime yet, set the repo variable AGENT_PACKAGE_KEY")
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "agent_gateway_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_GATEWAY_URL"
  value       = module.agentcore.gateway_url
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "agent_vector_bucket_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_VECTOR_BUCKET"
  value       = module.vectors.bucket_name
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "agent_vector_index_param" {
  source = "../../modules/ssm_put_value"

  name        = "${local.ssm_prefix}/env/agent/AGENT_VECTOR_INDEX"
  value       = module.vectors.index_name
  region      = var.aws_region
  aws_profile = var.aws_profile
}

# M8 (the outside watchdog): task 8.1 made the alarms, alert topic and dashboard;
# task 8.3 adds the prober and notifier Lambdas, the Scheduler and the probe
# alarms. The heartbeat comes from the pcbridge role's PutMetricData grant (in
# module.pc_identity). The Access service token is in module.edge; its id and
# secret land in SSM below, in parameters bootstrap created as placeholders. The
# ntfy.sh topic for the phone is the one value set by hand (task 8.4).
module "watchdog" {
  source = "../../modules/aws_watchdog"

  region               = var.aws_region
  account_id           = data.aws_caller_identity.current.account_id
  alert_email          = var.watchdog_alert_email
  lambda_source_dir    = "${path.root}/../../lambda"
  dashboard_url        = "${module.edge.app_url}/healthz"
  ntfy_url             = "${module.edge.ntfy_url}/v1/health"
  probe_alarms_enabled = true
}

# M9 9.6: alarm on role use from an unknown source, and on CloudTrail tampering.
# Its own SNS topic, delivered by the watchdog's notifier Lambda (same path to the
# phone). Confirm the event shape and the server's source address first:
# modules/aws_identity_alarm/README.md.
module "identity_alarm" {
  source = "../../modules/aws_identity_alarm"

  region          = var.aws_region
  account_id      = data.aws_caller_identity.current.account_id
  vps_role_arns   = [module.identity.role_arn, module.pc_identity.bridge_role_arn, module.agent_identity.role_arn]
  other_role_arns = [module.pc_identity.pc_role_arn]
  # IPv4 plus the server's IPv6 (Hetzner gives the host ::1 of its /64; add more
  # through var.identity_extra_source_ips if the lookup-events check shows another).
  allowed_source_ips     = concat([module.vps.ipv4, cidrhost(module.vps.ipv6_network, 1)], var.identity_extra_source_ips)
  notifier_function_name = module.watchdog.notifier_function_name
  notifier_function_arn  = module.watchdog.notifier_function_arn
}

module "watchdog_access_id_param" {
  source = "../../modules/ssm_put_value"

  name        = "/jarvis/watchdog/access_client_id"
  value       = module.edge.watchdog_client_id
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "watchdog_access_secret_param" {
  source = "../../modules/ssm_put_value"

  name        = "/jarvis/watchdog/access_client_secret"
  value       = module.edge.watchdog_client_secret
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "brain_access_id_param" {
  source = "../../modules/ssm_put_value"

  name        = "/jarvis/brain/access_client_id"
  value       = module.edge.brain_client_id
  region      = var.aws_region
  aws_profile = var.aws_profile
}

module "brain_access_secret_param" {
  source = "../../modules/ssm_put_value"

  name        = "/jarvis/brain/access_client_secret"
  value       = module.edge.brain_client_secret
  region      = var.aws_region
  aws_profile = var.aws_profile
}
