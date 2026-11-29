# ADR 0002: Edge, admin access and CI tokens (M1)

- **Status:** proposed, 2026-11-29

## Decisions
1. **Server: Hetzner CX23 (x86, 2 vCPU / 4 GB / 40 GB) in fsn1, $6.49/mo + $0.60 IPv4.**
   The plan said CAX11 (ARM). Since the 2026 price change, CAX11 costs $6.99 for the
   same 2 / 4 / 40, so x86 is now cheaper and also removes multi-arch image builds
   (Chromium and sherpa-onnx are simplest on amd64). Step up: CX33 (4 / 8 / 80, $9.99).
2. **No inbound ports.** A Hetzner firewall with zero inbound rules; sshd listens on
   loopback only. The server reaches the world only through cloudflared's outbound tunnel.
3. **Admin SSH through the tunnel, behind Access** (`ssh.<domain>`, laptop runs
   `cloudflared access ssh`), instead of Tailscale: one fewer agent and one fewer
   secret (no Tailscale auth key). Break-glass: the Hetzner web console / rescue mode.
4. **Access login: One-time PIN to the owner's email.** No OAuth client secret to manage.
   Google login can be added later without touching the apps.
5. **CI tokens split by trust.**
   - `plan` (any PR): **read-only** Hetzner and Cloudflare tokens, as GitHub secrets.
   - `apply` (`prod` environment, owner approval): the **read-write** tokens, read from
     SSM inside the job with the ci-apply role, masked, never stored in GitHub.
   A PR that changed the workflow could leak only read-only tokens.
6. **CloudTrail lives in bootstrap**, applied by a human, so CI can neither change nor
   silence the trail that records CI's own actions.
7. **Policy check (conftest) on every plan**, including the exact plan the apply job
   applies: any IAM role that trusts the GitHub OIDC provider must pin `aud` and pin `sub`
   to exact `repo:eyal270704-lab/jarvis-infra:` values. It fails closed on unknown trust
   policies and on roles without the workload boundary.

## Accepted risks
- **The tunnel token is in Terraform state** (the token data source) and in cloud-init
  on the server (root-only files). Whoever can read state can run a connector for this
  tunnel. State readers: the owner (SSO + MFA), ci-plan and ci-apply. ci-plan is
  reachable only from PRs on this repo; GitHub gives fork PRs no OIDC token. M2 moves
  secrets to SSM via IAM Roles Anywhere and adds token rotation.
- **`ignore_changes` on `user_data`:** cloud-init edits don't reach a running server.
  That's deliberate (no surprise rebuilds); `terraform apply -replace=...` rebuilds on purpose.
