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
modules/     hetzner_vps, cloudflare_edge, aws_vps_identity, ssm_put_value (later: aws_media, aws_queue, aws_watchdog, aws_agentcore)
envs/prod/   the live stack, composed from modules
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
  - The VPS uses IAM Roles Anywhere.
- State lives in S3 with native locking (`use_lockfile`).
- Changes go through a PR: fmt, validate, tflint, trivy and `plan` on the PR, then `apply` on merge behind an environment approval.
- Every plan passes a policy check (`policy/`, conftest): no IAM role may trust the GitHub OIDC provider unless `sub` is pinned to exact values for this repo; a role trusting Roles Anywhere must pin the certificate CN; only allowlisted providers and IAM types, and nothing that creates principals behind Terraform's back (CloudFormation, Cloud Control). Every S3 bucket must block public access and have ACLs disabled (`policy/s3_private.rego`, with a failing fixture in CI).
- The server deploys itself: a timer pulls jarvis-brain and runs `docker compose up -d --build`. Nothing connects in.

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
      until cutover, then set it to `1` (no rebuild: the server picks it up within 30 minutes).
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

**Rebuilding the server** loses two things, a WhatsApp relink **and a Claude login**: the workflow with `replace_server`, or
`terraform apply -replace=module.vps.hcloud_server.this`. The `wa-auth` and `claude-home` volumes go with the
old server, so relink wa-pill from the dashboard (ADR 0004) and log in again over SSH (ADR 0005). Nothing else is lost.
