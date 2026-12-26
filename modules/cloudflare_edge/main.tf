# The edge: a Cloudflare Tunnel (the server dials out, nothing dials in) and
# Cloudflare Access in front of every private hostname (zero-trust login at the
# edge, before a request ever reaches the server). Two hostnames have no Access
# app: ntfy (its own token auth) and the public Tech Services landing page.

locals {
  app_host       = "${var.app_subdomain}.${var.domain}"
  ssh_host       = "${var.ssh_subdomain}.${var.domain}"
  ntfy_host      = "${var.ntfy_subdomain}.${var.domain}"
  site_host      = "${var.site_subdomain}.${var.domain}"
  demo_saga_host = "${var.demo_saga_subdomain}.${var.domain}"
  demo_edu_host  = "${var.demo_edu_subdomain}.${var.domain}"
  bus_stage_host = "${var.bus_staging_subdomain}.${var.domain}"
  brain_host     = "${var.brain_subdomain}.${var.domain}"
}

# config_src = "cloudflare": the ingress rules live in Cloudflare (below), not in
# a file on the server, so Terraform owns them.
#
# The tunnel secret is generated here and the connector token is built locally
# (base64 of {"a": account, "t": tunnel, "s": secret}). Reading it back through
# the API would need Tunnel *Write*, which the read-only plan token must not have.
#
# Rotation: bump var.tunnel_secret_generation. The secret is updated in place on
# the same tunnel (same id, same DNS); the new token reaches the server through
# SSM, where the server's agent picks it up and restarts cloudflared.
resource "random_bytes" "tunnel_secret" {
  length = 32
  keepers = {
    generation = var.tunnel_secret_generation
  }
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "this" {
  account_id    = var.account_id
  name          = var.tunnel_name
  config_src    = "cloudflare"
  tunnel_secret = random_bytes.tunnel_secret.base64
}

locals {
  tunnel_token = base64encode(jsonencode({
    a = var.account_id
    t = cloudflare_zero_trust_tunnel_cloudflared.this.id
    s = random_bytes.tunnel_secret.base64
  }))
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "this" {
  account_id = var.account_id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.this.id

  config = {
    ingress = [
      { hostname = local.app_host, service = var.app_service },
      { hostname = local.ntfy_host, service = var.ntfy_service },
      { hostname = local.site_host, service = var.site_service },
      { hostname = local.demo_saga_host, service = var.demo_saga_service },
      { hostname = local.demo_edu_host, service = var.demo_edu_service },
      { hostname = local.bus_stage_host, service = var.bus_staging_service },
      # brainapi (jarvis-brain). cloudflared checks the Access JWT itself, so a request that did not pass this app's
      # policy never reaches the port. brainapi refuses a body without Content-Length, hence no chunked encoding.
      {
        hostname = local.brain_host
        service  = var.brain_service
        origin_request = {
          disable_chunked_encoding = true
          access = {
            required  = true
            team_name = var.access_team_name
            aud_tag   = [cloudflare_zero_trust_access_application.brain.aud]
          }
        }
      },
      { hostname = local.ssh_host, service = "ssh://localhost:22" },
      { service = "http_status:404" }, # anything else: refuse
    ]
  }
}

# ------------------------------------------------------------------ Access

# One-time PIN: Access emails a code to the address. No OAuth client or IdP
# secret to manage. Google login can replace it later without touching the apps.
resource "cloudflare_zero_trust_access_identity_provider" "otp" {
  account_id = var.account_id
  name       = "One-time PIN"
  type       = "onetimepin"
  config     = {}
}

resource "cloudflare_zero_trust_access_policy" "owner" {
  account_id = var.account_id
  name       = "owner only"
  decision   = "allow"
  include    = [for e in var.allowed_emails : { email = { email = e } }]
}

# The outside watchdog's prober (M8, task 8.3) is a machine, not a person: it gets
# one Access service token and a service-auth policy on the dashboard app only
# (not on ssh, not on the other apps), instead of any bypass. The token's id and
# secret go to SSM through ssm_put_value in envs/prod; the secret is sensitive
# everywhere (state is the only other place it lives).
# Rotation (v1): replace the token (terraform apply -replace=...watchdog); the new
# id and secret reach SSM on the same apply. In-place secret rotation
# (client_secret_version) also needs previous_client_secret_expires_at; left for later.
resource "cloudflare_zero_trust_access_service_token" "watchdog" {
  account_id = var.account_id
  name       = "jarvis-watchdog-prober"
  duration   = "8760h"
}

resource "cloudflare_zero_trust_access_policy" "watchdog" {
  account_id = var.account_id
  name       = "watchdog prober (service token)"
  decision   = "non_identity"
  include    = [{ service_token = { token_id = cloudflare_zero_trust_access_service_token.watchdog.id } }]
}

resource "cloudflare_zero_trust_access_application" "app" {
  account_id                = var.account_id
  name                      = "jarvis"
  type                      = "self_hosted"
  domain                    = local.app_host
  session_duration          = var.session_duration
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.otp.id]
  auto_redirect_to_identity = true
  policies = [
    { id = cloudflare_zero_trust_access_policy.owner.id, precedence = 1 },
    { id = cloudflare_zero_trust_access_policy.watchdog.id, precedence = 2 },
  ]
}

# Saga demo (client preview, fake data): the owner plus the client's own
# emails, on this one host only. The client emails are a separate sensitive
# variable, so the owner-only policy of every other app is untouched.
resource "cloudflare_zero_trust_access_policy" "demo_saga" {
  account_id = var.account_id
  name       = "saga demo: owner + client"
  decision   = "allow"
  include    = [for e in concat(var.allowed_emails, var.demo_saga_emails) : { email = { email = e } }]
}

resource "cloudflare_zero_trust_access_application" "demo_saga" {
  account_id                = var.account_id
  name                      = "demo-saga"
  type                      = "self_hosted"
  domain                    = local.demo_saga_host
  session_duration          = var.session_duration
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.otp.id]
  auto_redirect_to_identity = true
  policies                  = [{ id = cloudflare_zero_trust_access_policy.demo_saga.id, precedence = 1 }]
}

# Education platform demo (teacher side, invented data): owner only until Eyal adds viewers.
resource "cloudflare_zero_trust_access_application" "demo_edu" {
  account_id                = var.account_id
  name                      = "demo-edu"
  type                      = "self_hosted"
  domain                    = local.demo_edu_host
  session_duration          = var.session_duration
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.otp.id]
  auto_redirect_to_identity = true
  policies                  = [{ id = cloudflare_zero_trust_access_policy.owner.id, precedence = 1 }]
}

# Bus app staging copy (a branch being tried before it goes live): owner only,
# like the dashboard. The live bus app stays on the public services host.
resource "cloudflare_zero_trust_access_application" "bus_staging" {
  account_id                = var.account_id
  name                      = "bus-staging"
  type                      = "self_hosted"
  domain                    = local.bus_stage_host
  session_duration          = var.session_duration
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.otp.id]
  auto_redirect_to_identity = true
  policies                  = [{ id = cloudflare_zero_trust_access_policy.owner.id, precedence = 1 }]
}

# Laptop side: `cloudflared access ssh --hostname ssh.<domain>` as a ProxyCommand.
resource "cloudflare_zero_trust_access_application" "ssh" {
  account_id                = var.account_id
  name                      = "jarvis-ssh"
  type                      = "self_hosted"
  domain                    = local.ssh_host
  session_duration          = var.session_duration
  allowed_idps              = [cloudflare_zero_trust_access_identity_provider.otp.id]
  auto_redirect_to_identity = true
  policies                  = [{ id = cloudflare_zero_trust_access_policy.owner.id, precedence = 1 }]
}

# The brain database's API, for the PC only (a machine): its own app and its own service token, no login page and no
# identity provider. Everyone else is stopped here, before the tunnel, where all traffic shares one address.
resource "cloudflare_zero_trust_access_service_token" "brain" {
  account_id = var.account_id
  name       = "jarvis-brain-pc"
  duration   = "8760h"
}

resource "cloudflare_zero_trust_access_policy" "brain" {
  account_id = var.account_id
  name       = "brain: the PC's service token"
  decision   = "non_identity"
  include    = [{ service_token = { token_id = cloudflare_zero_trust_access_service_token.brain.id } }]
}

resource "cloudflare_zero_trust_access_application" "brain" {
  account_id                = var.account_id
  name                      = "jarvis-brain"
  type                      = "self_hosted"
  domain                    = local.brain_host
  app_launcher_visible      = false
  service_auth_401_redirect = true
  policies                  = [{ id = cloudflare_zero_trust_access_policy.brain.id, precedence = 1 }]
}

# -------------------------------------------------------------------- DNS

resource "cloudflare_dns_record" "brain" {
  zone_id    = var.zone_id
  name       = local.brain_host
  type       = "CNAME"
  content    = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  proxied    = true
  ttl        = 1
  comment    = "jarvis tunnel brainapi (terraform)"
  depends_on = [cloudflare_zero_trust_access_application.brain, cloudflare_zero_trust_tunnel_cloudflared_config.this]
}

# DNS last: a hostname resolves only after its Access app exists, so there is
# no window in which the tunnel serves it without a login in front.
resource "cloudflare_dns_record" "app" {
  zone_id    = var.zone_id
  name       = local.app_host
  type       = "CNAME"
  content    = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  proxied    = true
  ttl        = 1 # 1 = automatic (required for proxied records)
  comment    = "jarvis tunnel (terraform)"
  depends_on = [cloudflare_zero_trust_access_application.app]
}

# The Tech Services landing page is public on purpose (Eyal, Dec 14 2026: it is
# shared on social media). It is a static page with no secrets, no forms and no
# login, and its container takes no env files or volumes (docs/app-contract.md).
# Every other hostname keeps its Access app; this is the only one besides ntfy
# without one.
resource "cloudflare_dns_record" "site" {
  zone_id = var.zone_id
  name    = local.site_host
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1
  comment = "jarvis tunnel services site (terraform)"
}

resource "cloudflare_dns_record" "demo_saga" {
  zone_id    = var.zone_id
  name       = local.demo_saga_host
  type       = "CNAME"
  content    = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  proxied    = true
  ttl        = 1
  comment    = "jarvis tunnel saga demo (terraform)"
  depends_on = [cloudflare_zero_trust_access_application.demo_saga]
}

resource "cloudflare_dns_record" "demo_edu" {
  zone_id    = var.zone_id
  name       = local.demo_edu_host
  type       = "CNAME"
  content    = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  proxied    = true
  ttl        = 1
  comment    = "jarvis tunnel edu demo (terraform)"
  depends_on = [cloudflare_zero_trust_access_application.demo_edu]
}

resource "cloudflare_dns_record" "bus_staging" {
  zone_id    = var.zone_id
  name       = local.bus_stage_host
  type       = "CNAME"
  content    = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  proxied    = true
  ttl        = 1
  comment    = "jarvis tunnel bus staging (terraform)"
  depends_on = [cloudflare_zero_trust_access_application.bus_staging]
}

resource "cloudflare_dns_record" "ssh" {
  zone_id    = var.zone_id
  name       = local.ssh_host
  type       = "CNAME"
  content    = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  proxied    = true
  ttl        = 1
  comment    = "jarvis tunnel ssh (terraform)"
  depends_on = [cloudflare_zero_trust_access_application.ssh]
}

# ntfy is the one hostname with no Access app in front, on purpose: the ntfy
# iPhone app can't do an Access login. ntfy enforces its own token auth
# (deny-all by default, see docs/app-contract.md). No depends_on an Access app:
# there is none to wait for.
resource "cloudflare_dns_record" "ntfy" {
  zone_id = var.zone_id
  name    = local.ntfy_host
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.this.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1
  comment = "jarvis tunnel ntfy, no Access: ntfy token auth (terraform)"
}
