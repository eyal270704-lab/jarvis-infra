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
bootstrap/   one-time: S3 state bucket, GitHub OIDC role, budgets
modules/     hetzner_vps, cloudflare_edge, aws_baseline, aws_secrets, aws_media, aws_queue, aws_watchdog, aws_agentcore
envs/prod/   the live stack, composed from modules
compose/     docker-compose for the VPS
docs/adr/    architecture decision records
```

## Rules
- **No secrets in git, ever.**
  - Tokens live in AWS SSM Parameter Store (SecureString).
  - Terraform creates each parameter with a placeholder and `ignore_changes = [value]`, so real values never reach state or code.
  - `*.tfvars`, state and keys are git-ignored.
  - A gitleaks scan runs on every push, and GitHub push protection is on.
- **No long-lived cloud keys.**
  - Humans use IAM Identity Center (`aws sso login`).
  - CI uses GitHub OIDC.
  - The VPS uses IAM Roles Anywhere.
- State lives in S3 with native locking (`use_lockfile`).
- Changes go through a PR: fmt, validate, tflint, trivy and `plan` on the PR, then `apply` on merge behind an environment approval.
- Every plan passes a policy check (`policy/`, conftest): no IAM role may trust the GitHub OIDC provider unless `sub` is pinned to exact values for this repo.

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
