variable "region" {
  description = "AWS region for everything Jarvis runs in AWS."
  type        = string
  default     = "eu-central-1"
}

variable "aws_profile" {
  description = "Local AWS CLI profile (IAM Identity Center). Null in CI, where OIDC credentials come from the environment."
  type        = string
  default     = null
}

variable "github_sub_prefix" {
  description = "OIDC sub prefix of the only repo allowed to assume the CI roles. This repo uses GitHub's immutable subject format, owner@owner_id/repo@repo_id: if the repo is ever deleted and someone re-creates the same name, the new repo gets a new id and can't match. Check: gh api repos/<owner>/<repo>/actions/oidc/customization/sub"
  type        = string
  default     = "repo:eyal270704-lab@233341997/jarvis-infra@1475795913"
}

variable "budget_email" {
  description = "Where budget alerts go. Set it in terraform.tfvars (git-ignored), never in code."
  type        = string
  sensitive   = true
}

variable "budget_limits_usd" {
  description = "Monthly cost budgets. Each one alerts at 80% forecast and 100% actual."
  type        = map(number)
  default = {
    "jarvis-3usd"  = 3
    "jarvis-6usd"  = 6
    "jarvis-10usd" = 10
  }
}

variable "agent_budget_usd" {
  description = "Monthly limit of the M7 budget (Bedrock and AgentCore only). Warns by mail at 50% actual, 80% forecast and 100% actual; stops nothing."
  type        = number
  default     = 3
}

variable "app_parameters" {
  description = "SSM parameters under /jarvis/app/ (name => what it is). host/* is for the server itself; env/<group>/<NAME> becomes NAME in /run/jarvis/env/<group>.env for Docker Compose."
  type        = map(string)
  default = {
    "host/tunnel_token"                  = "cloudflared connector token. Written by the envs/prod apply, not by hand."
    "host/client_cert"                   = "Roles Anywhere client certificate (public). Written by the envs/prod apply on every renewal."
    "host/deploy_key"                    = "OpenSSH private key of the read-write deploy key on eyal270704-lab/jarvis-brain."
    "env/app/JARVIS_NTFY_TOKEN"          = "ntfy access token Jarvis publishes with (the jarvis user's, from NTFY_AUTH_TOKENS)."
    "env/app/JARVIS_NTFY_TOPIC"          = "ntfy topic name (a random string, treated as a secret)."
    "env/app/JARVIS_ACCESS_EMAILS"       = "Emails the dashboard lets in (Cloudflare Access identities), comma-separated."
    "env/app/JARVIS_PHONE_ALERTS"        = "1 = the server's loops push to the phone, 0 = they don't (the PC still does). Created as 0; set 1 at cutover."
    "env/claude/CLAUDE_CODE_OAUTH_TOKEN" = "Claude Code login for headless runs (claude setup-token). Pro plan, not an API key. Own file: not in the dashboard."
    "env/claude-rc/JARVIS_RC"            = "1 = the claude-rc container runs Remote Control (\"Jarvis\" on the phone), 0 = it idles. Created as 0; set 1 after the one-time login (M4)."
    "env/claude-rc/JARVIS_NTFY_TOKEN"    = "Publish-only ntfy token (ACL jarvis-claude:<topic>:wo) for pushes from the Claude containers. Not the jarvis token."
    "env/ig/IG_TOKEN"                    = "Instagram Graph API token. Own file: not in the dashboard."
    "env/ntfy/NTFY_AUTH_USERS"           = "ntfy server users, user:bcrypt-hash:role, comma-separated."
    "env/ntfy/NTFY_AUTH_TOKENS"          = "ntfy server tokens, user:token:label, comma-separated (Jarvis's and the phone's)."
    "env/ntfy/NTFY_AUTH_ACCESS"          = "ntfy server ACL, user:topic:permission (rw|ro|wo|deny), comma-separated, e.g. jarvis:<topic>:rw,phone:<topic>:ro."
    "env/wa/WA_PILL_TO"                  = "wa-pill recipient, phone number in international digits (no +). Personal data: only the wa-pill container sees it."
    "env/wa/WA_OWNER_PHONE"              = "Eyal's own WhatsApp number (international digits): the pairing code is requested for it and test sends go to it."
    "env/wa/WA_PILL_SEND"                = "1 = wa-pill sends the 21:00 message, 0 = dry run (logs would send). Created as 0; set 1 at the M3 cutover, after the PC task is off."
    "env/pcbridge/BRIDGE_CERT_B64"       = "pcbridge's Roles Anywhere certificate, PEM base64 on one line (public). Written by the envs/prod apply, not by hand."
    "env/pcbridge/BRIDGE_KEY_B64"        = "pcbridge's Roles Anywhere private key, PEM base64 on one line. Written by the envs/prod apply, not by hand. Own file: only the pcbridge container sees it."
    "env/pcbridge/BRIDGE_ANCHOR_ARN"     = "Roles Anywhere trust anchor ARN the bridge signs in against. Written by the envs/prod apply, not by hand."
    "env/pcbridge/BRIDGE_PROFILE_ARN"    = "Roles Anywhere profile ARN of the bridge (jarvis-pcbridge). Written by the envs/prod apply, not by hand."
    "env/pcbridge/BRIDGE_ROLE_ARN"       = "ARN of the bridge's role (jarvis-infra-pc-bridge). Written by the envs/prod apply, not by hand."
    "env/pcbridge/WATCHDOG_BEAT"         = "1 = pcbridge sends the M8 watchdog heartbeat to CloudWatch (Jarvis/VPS, one call a minute), 0 = it does not. Created as 0; set 1 at M8 task 8.4."
    "env/pcbridge/PC_QUEUE_URL"          = "URL of the PC job queue (jarvis-pc-jobs). Written by the envs/prod apply, not by hand."
    "env/pcbridge/PC_MEDIA_BUCKET"       = "Name of the media bucket (jarvis-media-<account>). Written by the envs/prod apply, not by hand."
    "env/pcbridge/PC_BRIDGE"             = "1 = the pcbridge container sends PC jobs and serves download links, 0 = it idles. Created as 0; set 1 after the PC worker is installed (M5)."
    "env/pcbridge/PC_DLQ_DRAIN"          = "1 = pcbridge records each message in the PC job dead-letter queue under .jarvis/pc/dead and then deletes it, 0 = it leaves the queue alone. Created as 0; set 1 after the bridge role may receive and delete on that queue."
    "env/agent/AGENT_CERT_B64"           = "agentbridge's Roles Anywhere certificate, PEM base64 on one line (public). Written by the envs/prod apply, not by hand."
    "env/agent/AGENT_KEY_B64"            = "agentbridge's Roles Anywhere private key, PEM base64 on one line. Written by the envs/prod apply, not by hand. Own file: only the agentbridge container sees it."
    "env/agent/AGENT_ANCHOR_ARN"         = "Roles Anywhere trust anchor ARN the agentbridge signs in against. Written by the envs/prod apply, not by hand."
    "env/agent/AGENT_PROFILE_ARN"        = "Roles Anywhere profile ARN of the agentbridge (jarvis-agent). Written by the envs/prod apply, not by hand."
    "env/agent/AGENT_ROLE_ARN"           = "ARN of the agentbridge's role (jarvis-infra-jarvis-agent). Written by the envs/prod apply, not by hand."
    "env/agent/AGENT_RUNTIME_ARN"        = "ARN of the researcher's AgentCore Runtime. Written by the envs/prod apply; stays a placeholder until the repo variable AGENT_PACKAGE_KEY names the code zip."
    "env/agent/AGENT_GATEWAY_URL"        = "URL of the AgentCore Gateway jarvis-vault. Written by the envs/prod apply, not by hand."
    "env/agent/AGENT_VECTOR_BUCKET"      = "Name of the S3 Vectors bucket (jarvis-vault-vectors). Written by the envs/prod apply, not by hand."
    "env/agent/AGENT_VECTOR_INDEX"       = "Name of the S3 Vectors index (vault-notes). Written by the envs/prod apply, not by hand."
    "env/agent/AGENT_BRIDGE"             = "1 = the agentbridge container runs research jobs and semantic search, 0 = it idles. Created as 0; set 1 by hand after the first paid run is quoted and approved (M7)."
  }

  validation {
    condition     = alltrue([for k in keys(var.app_parameters) : can(regex("^(host/[a-z0-9_]+|env/[a-z0-9][a-z0-9_-]*/[A-Za-z_][A-Za-z0-9_]*)$", k))])
    error_message = "Names are host/<name> or env/<group>/<ENV_NAME>."
  }
}

variable "watchdog_parameters" {
  description = "SSM parameters under /jarvis/watchdog/ (name => what it is), read by the watchdog Lambdas (M8). Not under /jarvis/app: the server must never receive them."
  type        = map(string)
  default = {
    "access_client_id"     = "Cloudflare Access service token id of the watchdog prober (CF-Access-Client-Id). Written by the envs/prod apply, not by hand."
    "access_client_secret" = "Cloudflare Access service token secret of the watchdog prober (CF-Access-Client-Secret). Written by the envs/prod apply, not by hand."
    "ntfy_sh_topic"        = "Secret topic on public ntfy.sh the notifier Lambda posts alerts to. Set by hand (task 8.4); the phone subscribes to the same topic. Never put it in the vault or git."
  }

  validation {
    condition     = alltrue([for k in keys(var.watchdog_parameters) : can(regex("^[a-z][a-z0-9_]*$", k))])
    error_message = "Names are lower_snake_case."
  }
}

# The brain database (jarvis-brain deploy/BRAIN-DB.md).
variable "brain_app_parameters" {
  description = "More SSM parameters under /jarvis/app/, same rules as app_parameters."
  type        = map(string)
  default = {
    "env/brainapi/BRAINAPI_HASHES_RC"     = "SHA-256 of the rc client's brainapi token. Set by jarvis-brain deploy/brain/make_secrets.py."
    "env/brainapi/BRAINAPI_HASHES_JOBS"   = "SHA-256 of the jobs client's brainapi token. Set by jarvis-brain deploy/brain/make_secrets.py."
    "env/brainapi/BRAINAPI_HASHES_PC"     = "SHA-256 of the pc client's brainapi token. Set by jarvis-brain deploy/brain/make_secrets.py."
    "env/brainapi/BRAINAPI_HASHES_DASH"   = "SHA-256 of the dash client's brainapi token. Set by jarvis-brain deploy/brain/make_secrets.py."
    "env/brainapi/BRAINAPI_HASHES_LOOPS"  = "SHA-256 of the loops client's brainapi token. Set by jarvis-brain deploy/brain/make_secrets.py."
    "env/brainapi/BRAINAPI_HASHES_EXPORT" = "SHA-256 of the export client's brainapi token. Set by jarvis-brain deploy/brain/make_secrets.py."
    "env/brainapi/PGPASSWORD"             = "Password of the database role brain_app. brainapi only."
    "env/brain-pg/POSTGRES_PASSWORD"      = "Postgres superuser password. The postgres container only."
    "env/brain-owner/PGPASSWORD"          = "Password of the database role brain_owner. Migrations only."
    "env/brain-rc/BRAINAPI_TOKEN"         = "The rc client's brainapi token. Its own file."
    "env/brain-jobs/BRAINAPI_TOKEN"       = "The jobs client's brainapi token. Its own file."
    "env/brain-dash/BRAINAPI_TOKEN"       = "The dash client's brainapi token. Its own file."
    "env/brain-loops/BRAINAPI_TOKEN"      = "The loops client's brainapi token. Its own file."
  }
}

variable "brain_parameters" {
  description = "SSM parameters under /jarvis/brain/: what only the PC needs. Not under /jarvis/app: the server must never receive them."
  type        = map(string)
  default = {
    "pc_token"             = "The PC's brainapi token. Set by jarvis-brain deploy/brain/make_secrets.py."
    "access_client_id"     = "Access service token id of the brain hostname. Written by the envs/prod apply, not by hand."
    "access_client_secret" = "Access service token secret of the brain hostname. Written by the envs/prod apply, not by hand."
  }
}

# The brain database's backups (jarvis-brain deploy/BRAIN-DB.md, step 10).
variable "brain_backup_parameters" {
  description = "More SSM parameters under /jarvis/app/, same rules as app_parameters: the env file of the brain-backup container."
  type        = map(string)
  default = {
    "env/brain-backup/PGPASSWORD"           = "Password of the database role brain_backup (read-only, runs pg_dump). The brain-backup container only. Set by jarvis-brain deploy/brain/make_secrets.py."
    "env/brain-backup/BRAIN_DRILL_PASSWORD" = "Password of the database role brain_drill (CREATEDB, no access to brain; the weekly restore drill). The brain-backup container only. Set by make_secrets.py."
    "env/brain-backup/BRAIN_BACKUP_KEY"     = "Key that seals the brain backups: base64 of 32 random bytes. The brain-backup container only. A copy is kept off AWS by hand: without it no backup opens. Set by make_secrets.py, never printed."
  }
}
