# jarvis-infra

Infrastructure as code for **Jarvis**, a personal AI chief-of-staff agent, moving from a laptop to an always-on cloud setup.

- **Hetzner Cloud** ARM VPS: the always-on core (dashboard, scheduled loops, push notifications, WhatsApp bridge), run with Docker Compose.
- **Cloudflare**: DNS, Tunnel (no inbound ports) and Access (zero-trust login).
- **AWS** (eu-central-1), on demand and pay per use:
  - IAM Identity Center
  - GitHub OIDC
  - SSM Parameter Store
  - S3
  - SQS
  - EventBridge Scheduler and Lambda
  - Bedrock and AgentCore

The always-on budget is $5–10 a month.

## Layout
```
bootstrap/   human-applied: S3 state bucket, GitHub OIDC roles, budgets, CloudTrail, the SSM parameters
modules/     hetzner_vps, cloudflare_edge, aws_vps_identity, aws_media, aws_queue, aws_pc_identity, aws_bedrock_invoke, aws_s3_vectors, aws_agentcore, aws_agent_identity, ssm_put_value (later: aws_watchdog)
envs/prod/   the live stack, composed from modules
envs/edu/    the education pilot on Google Cloud (modules gcp_edu_app, cloudflare_edu_domain): separate, applied by hand, not applied yet
docs/adr/    architecture decision records
docs/app-contract.md   what the server gives the app (jarvis-brain) and expects back
```
The app and its `deploy/compose.yaml` live in jarvis-brain; the server pulls and builds it (ADR 0003).

## Rules
- **No secrets in git, ever.**
  - Tokens live in AWS SSM Parameter Store (SecureString).
  - Terraform (bootstrap) creates each parameter with a write-only placeholder (`value_wo`), so real values never reach state or code. Not `ignore_changes = [value]`: that still stores the value the refresh reads.
  - `*.tfvars`, state and keys are git-ignored.
  - A gitleaks scan runs on every push, and GitHub push protection is on.
- **No long-lived cloud keys.**
  - Humans use IAM Identity Center (`aws sso login`).
  - CI uses GitHub OIDC.
  - The VPS, the PC edge worker, the pcbridge container and the agentbridge container use IAM Roles Anywhere (one CA; the PC's key is made on the PC and never reaches Terraform).
- State lives in S3 with native locking (`use_lockfile`).
- Changes go through a PR: fmt, validate, tflint, trivy and `plan` on the PR, then `apply` on merge behind an environment approval.
- Every plan passes a policy check (`policy/`, conftest): no IAM role may trust the GitHub OIDC provider unless `sub` is pinned to exact values for this repo; a role trusting Roles Anywhere must pin the issuer and one certificate CN from an allowlist (`jarvis-1`, `jarvis-pc`, `jarvis-pcbridge`, `jarvis-agent`); only allowlisted providers and IAM types, and nothing that creates principals behind Terraform's back (CloudFormation, Cloud Control). Every S3 bucket must block public access and have ACLs disabled (`policy/s3_private.rego`, with a failing fixture in CI). A policy that allows Bedrock must name its actions and full resource ARNs, never a wildcard, and no AWS-managed policy is attached (`policy/bedrock_scope.rego`).
- The server deploys itself: a timer pulls jarvis-brain and runs `docker compose up -d --build`. Nothing connects in.
- **`envs/edu` will hold children's data, so it has stricter rules** (ADR 0009, `policy/gcp_edu.rego`): everything in Tel Aviv, no public database, 7 days of backups, no secret values in state. CI plans it without any Google credential (`envs/edu/tests/offline_plan.sh`) and never applies it; the steps are in `docs/runbooks/edu-pilot.md`.

## Setup (once, before the first plan)
1. **Cloudflare Zero Trust:** open Zero Trust in the dashboard once, pick a team name and
   the Free plan. Access apps and the One-time PIN login can't be created until the
   organization exists.
2. **Tokens.** Read-only ones go to GitHub (plan); read-write ones go to SSM (apply).

   | Token | Where | Scopes |
   | - | - | - |
   | Hetzner RO | GitHub secret `HCLOUD_TOKEN_RO` | project token, **Read** |
   | Hetzner RW | SSM `/jarvis/hetzner/api_token` | project token, **Read & Write** |
   | Cloudflare RO | GitHub secret `CLOUDFLARE_API_TOKEN_RO` | Account: Cloudflare Tunnel **Read**; Access: Apps and Policies **Read**; Access: Organizations, Identity Providers, and Groups **Read**. Zone (this zone): Zone **Read**, DNS **Read** |
   | Cloudflare RW | SSM `/jarvis/cloudflare/api_token` | the same, with **Edit** instead of Read (Zone stays Read) |

3. **GitHub:** secret `ACCESS_ALLOWED_EMAILS` (a JSON list, e.g. `["me@example.com"]`); variables
   `AWS_PLAN_ROLE_ARN`, `AWS_APPLY_ROLE_ARN` and `TF_STATE_BUCKET` (bootstrap outputs).
4. **bootstrap** is applied by hand (`aws sso login`, then plan and apply in `bootstrap/`).
   CI never applies it.

The read-write tokens are never in GitHub: the `prod` apply job reads them from SSM.

5. **M2, the app** (ADR 0003, before merging the M2 PR):
   1. Apply bootstrap: it creates the `/jarvis/app/...` parameters as placeholders
      (`env/app/JARVIS_PHONE_ALERTS` starts as `0`). This apply **deletes** the old names
      `env/app/NTFY_TOKEN`, `env/app/NTFY_TOPIC`, `env/app/CLAUDE_CODE_OAUTH_TOKEN` and
      `env/app/IG_TOKEN`: if you already set any of them, read it first with
      `aws ssm get-parameter --with-decryption --name /jarvis/app/<old name> --query Parameter.Value --output text`
      and put it back under its new name in step 3.
   2. `ssh-keygen -t ed25519 -N "" -C jarvis-1-deploy -f deploy_key`; add `deploy_key.pub` to
      jarvis-brain → Settings → Deploy keys, **Allow write access**; then
      `aws ssm put-parameter --overwrite --type SecureString --name /jarvis/app/host/deploy_key --value "$(cat deploy_key)"`
      and delete both files.
   3. The same `put-parameter` for each `env/...` value (table in `docs/app-contract.md`):
      `env/app/JARVIS_NTFY_TOKEN`, `env/app/JARVIS_NTFY_TOPIC`, `env/app/JARVIS_ACCESS_EMAILS`
      (e.g. `you@example.com`), `env/claude/CLAUDE_CODE_OAUTH_TOKEN`, `env/ig/IG_TOKEN`,
      `env/ntfy/NTFY_AUTH_USERS`, `env/ntfy/NTFY_AUTH_TOKENS`, `env/ntfy/NTFY_AUTH_ACCESS`
      (e.g. `jarvis:<topic>:rw,phone:<topic>:ro`). Leave `env/app/JARVIS_PHONE_ALERTS` at `0`
      until cutover, then set it to `1` (no rebuild: the server picks it up within 6 hours, or at once with `jarvis-secrets`).
   4. Merge, but **reject** the apply the merge starts (it would rotate the tunnel under the
      old server). Run the terraform workflow by hand on main with **replace_server** and
      approve that one: a single apply rotates the tunnel, creates the identity, writes the
      token and rebuilds the server.

   The CA, the server's key and the tunnel token need nothing from you.

6. **M3, WhatsApp** (ADR 0004, before merging the jarvis-brain M3 PR):
   1. Apply bootstrap: it creates `env/wa/WA_PILL_TO`, `env/wa/WA_OWNER_PHONE` (placeholders)
      and `env/wa/WA_PILL_SEND` (`0`).
   2. `put-parameter` the two numbers (international digits, no `+`). Leave `WA_PILL_SEND` at `0`.
   3. Merge the app PR. wa-pill comes up in dry run; link it from the dashboard (pairing code).
   4. Cutover: turn the PC's "WA Pill Reminder" task off **first**, then set `WA_PILL_SEND` to `1`.
      Rollback is the reverse order.

   No server rebuild: wa-pill lives under `deploy/`, a watched path.

7. **M4, Remote Control** (ADR 0005, before merging the jarvis-brain M4 PR):
   1. Apply bootstrap: it creates `env/claude-rc/JARVIS_RC` (`0`) and
      `env/claude-rc/JARVIS_NTFY_TOKEN` (placeholder). Expect 2 adds, 0 change, 0 destroy.
   2. Add the `jarvis-claude` user, token and a `wo` ACL entry to `env/ntfy/*`, then
      `put-parameter` that token into `env/claude-rc/JARVIS_NTFY_TOKEN`.
   3. Merge this PR and approve the prod apply. The plan must say **1 to change, 0 to
      destroy**: an in-place `server_type` cx23 to cx33 with `keep_disk = true` (the disk stays
      40 GB, so `cx23` stays a rollback). The CI guard fails any plan that deletes the
      server. Do it outside 20:30 to 21:35 (wa-pill's window); downtime is about 2 to 5 min.
      Check: `docker compose ps` healthy, wa-pill still `open` with no relink, `free -g` shows 8 GB.
   4. Merge the app PR. Put `claude setup-token` into `env/claude/CLAUDE_CODE_OAUTH_TOKEN`
      (jobs only). Then log in once over SSH (`docker compose -p jarvis exec -it claude-rc claude`,
      `/login`, trust `/srv/jarvis-brain`) and set `JARVIS_RC` to `1`.

8. **M5, the PC edge worker** (ADR 0006; the contract is in `docs/app-contract.md`). Steps 1 and 2
   are Terraform and CI; the rest are on the laptop and are yours (tier 3). Do them in this order.
   1. **Bootstrap:** apply it. It creates the eight `env/pcbridge/*` parameters as placeholders
      (`PC_BRIDGE` as `0`). Expect **8 to add, 0 to change, 0 to destroy**. Do this before the
      prod apply: the apply writes seven of them and fails if they don't exist.
   2. **Merge this PR and approve the prod apply.** The plan must be **adds only, 0 to change,
      0 to destroy**: the media bucket, the two queues and their policies, the two roles and profiles, the bridge key
      and certificate, and seven `terraform_data` writes to SSM (28 adds; 29 once `PC_CSR_PEM` is
      set). The server is not touched, so no rebuild and no restart; keep to the usual window anyway
      (not 20:30 to 21:35). Re-read the S3 price on the pricing page first (the ADR's figure is from
      memory). The outputs you need later (none secret): `pc_role_arn`, `pc_profile_arn`,
      `trust_anchor_arn`, `ca_cert_pem`, `pc_queue_url` and `media_bucket_name`.
   3. **On the laptop, install the helper:** download `aws_signing_helper.exe` from the official
      AWS page (IAM Roles Anywhere, "Credential helper"), compare its SHA-256 with the one on that
      page, and put it in a folder on your `PATH` (for example `C:\Users\<you>\bin`).
   4. **Make the key and the request** (key non-exportable, in your user's certificate store). Save
      this as `jarvis-pc.inf`:
      ```ini
      [NewRequest]
      Subject = "CN=jarvis-pc"
      KeyAlgorithm = ECDSA_P256
      KeyLength = 256
      Exportable = FALSE
      MachineKeySet = FALSE
      KeyUsage = 0x80
      ProviderName = "Microsoft Software Key Storage Provider"
      RequestType = PKCS10

      [EnhancedKeyUsageExtension]
      OID = 1.3.6.1.5.5.7.3.2
      ```
      ```powershell
      certreq -new jarvis-pc.inf jarvis-pc.csr
      ```
      The subject must be exactly `CN=jarvis-pc` (no `O=`): the role trusts nothing else, and CI
      refuses a request whose subject is anything else. certreq writes the
      header as `NEW CERTIFICATE REQUEST`; Terraform wants `CERTIFICATE REQUEST` and Unix line endings, so fix both:
      ```powershell
      (Get-Content -Raw jarvis-pc.csr) -replace 'NEW CERTIFICATE REQUEST', 'CERTIFICATE REQUEST' -replace "`r`n", "`n" | Set-Content -NoNewline jarvis-pc.csr
      ```
      (Not yet tried on this Windows build; if `certreq` refuses ECDSA, tell Jarvis before changing
      the algorithm.)
   5. **Hand the request to Terraform.** The `.csr` is public. Set the repo variable and run the
      terraform workflow by hand on `main` (no `replace_server`):
      ```powershell
      Get-Content -Raw jarvis-pc.csr | gh variable set PC_CSR_PEM --repo eyal270704-lab/jarvis-infra
      gh workflow run terraform --repo eyal270704-lab/jarvis-infra --ref main
      ```
      The plan must show **1 to add** (`tls_locally_signed_cert.pc[0]`), nothing else. Approve it.
   6. **Fetch the certificate and bind it to the key.** From a checkout of `main` that has the
      approved apply (outputs are read from the state, so this needs your SSO login and a
      `backend.hcl`, which is git-ignored):
      ```powershell
      git switch main; git pull
      aws sso login --profile jarvis-admin
      Copy-Item envs/prod/backend.hcl.example envs/prod/backend.hcl   # fill in the account id in bucket
      terraform -chdir=envs/prod init -backend-config=backend.hcl
      terraform -chdir=envs/prod output -raw pc_client_cert_pem | Out-File -Encoding ascii jarvis-pc.crt
      certreq -accept jarvis-pc.crt
      ```
      If `-accept` complains about the chain, tell Jarvis; don't trust the CA machine-wide on
      your own. Then delete `jarvis-pc.inf`, `.csr` and `.crt`: nothing secret is in them, but
      nothing needs them.
   7. **The AWS profile.** In `~/.aws/config` (the app's installer may write this later), one line
      for `credential_process`, with the three ARNs from the apply outputs:
      ```ini
      [profile jarvis-pc]
      region = eu-central-1
      credential_process = aws_signing_helper credential-process --trust-anchor-arn <trust_anchor_arn> --profile-arn <pc_profile_arn> --role-arn <pc_role_arn> --cert-selector "Key=x509Subject,Value=CN=jarvis-pc"
      ```
      Check:
      ```powershell
      aws sts get-caller-identity --profile jarvis-pc
      ```
      The ARN must end in `assumed-role/jarvis-infra-jarvis-pc/...`. If it does, nothing on disk
      holds the private key: it is in the store.
   8. **Merge the app PR** (jarvis-brain; only after the M3 21:00 message is confirmed). The deploy
      timer starts `pcbridge` **idle** (`PC_BRIDGE=0`); `docker compose -p jarvis ps` must show
      all services healthy.
   9. **Install the worker:** run `scripts/install-pcworker.ps1` (a scheduled task). The worker
      log shows "polling".
   10. **Switch it on:** `put-parameter` `/jarvis/app/env/pcbridge/PC_BRIDGE` to `1`, then on the
       server `jarvis-secrets` and `jarvis-deploy` (or wait up to 6 hours). Proof, in this order:
       a harmless Chrome-profile job asked from a server session runs while the laptop is awake
       (start push, the file lands in `renders/`, the push link opens it on the phone); the same
       with the lid closed (it waits, then runs after wake); a poison message lands in the DLQ
       after three receives; `ig.py --dry-run` passes the S3 checks.
   11. **Rollback** at any point: `PC_BRIDGE=0` (jobs fall back to "run it on Jarvis-PC"), or
       disable the scheduled task, or put `.jarvis/pc/paused` in place. Nothing queued is lost
       (4 days of retention). To cut the PC off from AWS: disable the Roles Anywhere profile
       `jarvis-jarvis-pc`.

   **Renewal.** The bridge's certificate renews itself like the server's (the apply rewrites SSM).
   The PC's lasts a year: inside the last 30 days a plan shows it replaced from the same request;
   fetch it as in 6 and run `certreq -accept` again, no new key.

   **No ntfy token for the PC** (Q-185): the server side sends the pushes.

9. **M7, the AgentCore researcher and semantic search** (ADR 0007; the contract is in
   `docs/app-contract.md`). This PR changes bootstrap: order is bootstrap apply, then merge,
   then prod apply. Steps 1 to 3 are yours (tier 3); nothing here spends money until step 6.
   1. **Bootstrap:** apply it. It creates the ten `env/agent/*` parameters as placeholders
      (`AGENT_BRIDGE` as `0`) and the budget `jarvis-m7-agent-3usd` (mail only: it warns, it does
      not stop spend). Expect **11 to add, 0 to change, 0 to destroy**.
   2. **Merge this PR and approve the prod apply.** The plan must be **adds only, 0 to change,
      0 to destroy**: the vector bucket and index, the code bucket (7 resources), the gateway, its two roles
      and the runtime's two policies, the agentbridge certificate, key, role, policy and profile, and nine `terraform_data`
      writes to SSM (29 adds in all). The server is not touched. There is no Runtime yet.
   3. **Later, when the app has built the researcher's zip:** `aws s3 cp` it to the code bucket
      (`agent_package_bucket` output), then set the repo variables and run the workflow by hand on `main`:
      ```powershell
      gh variable set AGENT_PACKAGE_KEY --repo eyal270704-lab/jarvis-infra --body "<key of the zip>"
      gh workflow run terraform --repo eyal270704-lab/jarvis-infra --ref main
      ```
      **This plan is not "adds only".** Expect 3 to add, 0 to change, 1 to destroy: the Runtime, the agent role's
      runtime-invoke policy, and the `AGENT_RUNTIME_ARN` SSM write replaced (the value goes from a placeholder to
      the ARN; the destroy only drops its trigger record, the parameter itself is overwritten). Anything else, or a
      destroy of a real resource, stop. Approve it.
   4. **Merge the app PR** (jarvis-brain): the deploy timer starts `agentbridge` idle (`AGENT_BRIDGE=0`).
   5. **Switch on:** `put-parameter` `/jarvis/app/env/agent/AGENT_BRIDGE` to `1`, then `jarvis-secrets` and
      `jarvis-deploy` on the server. The first paid run is quoted to you first.
   6. **Rollback:** `AGENT_BRIDGE=0`, or disable the Roles Anywhere profile `jarvis-agent`.

**Rebuilding the server** loses two things, a WhatsApp relink **and a Claude login**: the workflow with `replace_server`, or
`terraform apply -replace=module.vps.hcloud_server.this`. The `wa-auth` and `claude-home` volumes go with the
old server, so relink wa-pill from the dashboard (ADR 0004) and log in again over SSH (ADR 0005). Nothing else is lost.
