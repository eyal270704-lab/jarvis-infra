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
   secret (no Tailscale auth key). SSH therefore depends on cloudflared being healthy.
   Break-glass is **rescue mode only** (Hetzner boots a rescue system with an SSH key,
   mount the disk and fix it): no account has a password, so the web console can't log in.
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
   to exact `repo:eyal270704-lab@233341997/jarvis-infra@1475795913:` values (GitHub's
   immutable subject format, which this repo's tokens carry; the names-only form is rejected). It fails closed on unknown trust
   policies and on roles without the workload boundary.

## Accepted risks
- **The tunnel secret is in Terraform state** (`random_bytes`). Whoever can read state
  can run a connector for this tunnel. State readers: the owner (SSO + MFA), ci-plan and
  ci-apply. ci-plan is reachable only from PRs on this repo; GitHub gives fork PRs no
  OIDC token.
- **On the server**, the token sits in `/etc/cloudflared/tunnel.env` (0600 root, read by
  systemd; cloudflared runs as a dynamic user), but it is also inside `user_data`, and
  the Hetzner metadata service (`169.254.169.254/hetzner/v1/userdata`) serves that to
  **any local process** without auth. In M1 nothing else runs on the box.
  **M2 (before any container):** block the metadata endpoint for everything but root
  (nftables owner match + Docker `DOCKER-USER` rule), move secrets to SSM via IAM Roles
  Anywhere, and rotate the tunnel secret once delivery no longer uses user_data.
  **Done in ADR 0003:** guard (own nftables table, output + forward hooks), token from SSM,
  secret rotated. user_data still carries the Roles Anywhere key, root-only on the box
  and useless off the server's IPs.
- **`ignore_changes` on `user_data`:** cloud-init edits don't reach a running server.
  That's deliberate (no surprise rebuilds); `terraform apply -replace=...` rebuilds on purpose.
