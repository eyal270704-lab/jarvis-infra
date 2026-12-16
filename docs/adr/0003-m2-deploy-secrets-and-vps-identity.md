# ADR 0003: Deploy, secrets and the server's AWS identity (M2)

- **Status:** proposed, 2026-11-29

## Context
M2 runs the app (eyal270704-lab/jarvis-brain: dashboard, loops, ntfy, autosave) on
jarvis-1 with Docker Compose. The server has no inbound ports and must stay that way.
It needs secrets (tunnel token, a read-write deploy key, app tokens) without static
AWS keys. M1 left three things to fix before any container runs (ADR 0002, Accepted
risks): the metadata service hands user_data to any local process, the tunnel token
lives in user_data, and the policy check only sees `aws_iam_role`.

## Decisions

### 1. Deploy by pull, not push
A systemd timer on the server (`jarvis-deploy.timer`, every 2 minutes) runs
`/usr/local/sbin/jarvis-deploy`:
1. clones jarvis-brain to `/srv/jarvis-brain` once (as `jarvis-app`, over SSH with the deploy key);
2. fast-forwards to `origin/main` under the app's own git lock (`.git/jarvis-git.lock`,
   the `mkdir` lock of `scripts/git-lock.sh`), so it never races the autosave container.
   Local commits or conflicting edits are left to autosave, which already rebases and pushes;
3. refuses a compose file that could undo the metadata guard or own the host (privileged,
   `network_mode: host`, `pid: host`, dangerous `cap_add`, devices). Host paths are an
   allowlist: bind mounts only from the checkout, `secrets:`/`configs:` files only from the
   checkout or `/run/jarvis/secrets`, resolved with `realpath` so `..` and symlinks can't
   point out; named volumes with `driver_opts` (a bind or device in disguise) are refused.
   This is **a guard against mistakes in jarvis-brain, not a boundary against a malicious
   `main`**: whoever controls `main` controls what the server builds and runs, and a
   container can still race a symlink in after the check (accepted risks);
4. runs `docker compose up -d --build --remove-orphans` on `deploy/compose.yaml` when the
   watched paths (`deploy dashboard scripts`, not the vault), the secrets or the compose
   settings changed. A failed deploy is retried on the next change or after an hour.
   `claude-rc` is left out of that `up` while it runs and its own inputs are unchanged
   (its compose settings, env values, and the Dockerfile and build args of its image),
   because recreating it ends the live Remote Control sessions (added 2026-12-16). The
   checkout is mounted, so a change to `rc.sh` waits for its next start.
   The checkout is writable by the containers, so compose.yaml could change between the
   check and `up`: `docker compose config` renders it once into
   `/run/jarvis-deploy/compose.rendered.yaml` (root, 0600, absolute paths, env values
   inlined), the check runs on what compose reads back from that file, and `up -f` uses it.

Images are built on the server; no registry.

Rejected:
- **CI pushes over the tunnel** (`cloudflared access ssh` with a service token): a
  CI-to-server path with a standing credential in GitHub.
- **Self-hosted Actions runner on the server:** runs workflow code from PR branches on prod.
- **Build in CI, push to GHCR, pull on the server:** a second pipeline and pull credentials,
  for an app that builds in a few minutes on the box.

### 2. Edge
- `jarvis.<domain>` → `http://127.0.0.1:7777` (dashboard), behind Access as before.
- `ntfy.<domain>` → `http://127.0.0.1:2586`, **not** behind Access: the ntfy iPhone app
  can't do an Access login. ntfy's own auth protects it (deny-all by default, tokens).
- **Precondition for any Access Bypass or service-token path** (say, for the phone's Done and
  +1h buttons): the dashboard must first verify the `Cf-Access-Jwt-Assertion` JWT (signature
  against the team's certs, `aud`, expiry) instead of trusting the
  `Cf-Access-Authenticated-User-Email` header, which any container on the compose network can
  forge. Until it does, every dashboard path stays behind Access with no bypass.
- Docker's default bind address is `127.0.0.1` (`daemon.json` `"ip"`), so a published
  port is reachable only by cloudflared on the host, even if a compose file forgets the
  address. The Hetzner firewall still has zero inbound rules.

### 3. Secrets in SSM, created by bootstrap
SecureString, standard tier, under `/jarvis/app/` (layout in `docs/app-contract.md`):
`host/*` is for the server itself, `env/<group>/<NAME>` becomes `NAME` in
`/run/jarvis/env/<group>.env` for compose. Groups are the unit of exposure: `env/app`
(ntfy token and topic, Access emails, phone-alerts switch) goes to the dashboard and the
loops; the Claude token (`env/claude`) and the Instagram token (`env/ig`) have their own
files, so the internet-facing dashboard never holds them.

- **Created in bootstrap, not envs/prod.** The aws provider refreshes `aws_ssm_parameter`
  with `GetParameter WithDecryption` on every plan, and the PR plan role is denied
  `ssm:GetParameter*` and `kms:Decrypt` on purpose (plan logs are public). So no
  CI-planned stack may manage that resource. Bootstrap is applied by a human anyway.
- **`value_wo` (write-only), not `value` + `ignore_changes`.** `ignore_changes` only stops
  the diff: the refresh still stores the real value it read in state. With `value_wo`
  nothing is stored and the placeholder is written once (`value_wo_version = 1`).
- **Generated values** (tunnel token, client certificate) are written by envs/prod at
  apply time with `aws ssm put-parameter` (`modules/ssm_put_value`, a `terraform_data`
  local-exec), so no read happens at plan time. It fails if bootstrap hasn't created
  the name yet.
- **Bootstrap state is now off limits to CI** (ci-plan and ci-apply denied `GetObject`
  on `bootstrap/*`). CI never plans bootstrap; its state is the human side.

### 4. The server's AWS identity: IAM Roles Anywhere with our own CA, made by Terraform

CA options:

| Option | Cost | Keys | Steps for Eyal |
| - | - | - | - |
| ACM Private CA | ~$400/mo (general), $50/mo (short-lived mode) | AWS-held | none |
| Offline CA on the laptop, server key made on the server, CSR signed by hand | $0 | never in state | sign a CSR on every rebuild, keep the CA key safe |
| **CA made by Terraform (`tls` provider)** | **$0** | **in envs/prod state** | **none** |

Chosen: the Terraform CA, because what makes it sound is not where the CA key sits but
what any key from it can do:

| Key | Generated by | Lives in | Readable by |
| - | - | - | - |
| CA private key (ECDSA P-256) | Terraform, `tls_private_key.ca` | envs/prod state in S3 (SSE-S3, versioned), nowhere else | Eyal, ci-plan, ci-apply |
| CA certificate (10 y) | Terraform | state, the trust anchor | public |
| Server key (ECDSA P-256) | Terraform, `tls_private_key.client` | state; user_data; `/etc/jarvis/pki/client.key` (0600 root) | Eyal, ci-plan, ci-apply; on the box root only |
| Server certificate (CN `jarvis-1`, 1 y) | Terraform, signed by the CA | state, user_data, SSM `host/client_cert`, `/etc/jarvis/pki/client.crt` | public |

Controls on the role (`jarvis-infra-jarvis-1`, with the workload boundary):
- **Permissions:** `ssm:GetParameter*` on `/jarvis/app` and `/jarvis/app/*`, `kms:Decrypt`
  only via SSM and only with a `PARAMETER_ARN` under that prefix. Nothing else.
- **Deny everything off the server's IPs** (`aws:SourceIp` not in its IPv4/32 and IPv6/64,
  calls AWS makes on our behalf exempt via `aws:ViaAWSService`). This control does the
  real work: a state reader who mints a certificate gets credentials that fail from
  anywhere but the server, and an attacker on the server is already root there.
- **Trust:** Roles Anywhere only, `aws:SourceArn` this account's trust anchors in
  eu-central-1, subject CN `jarvis-1`, issuer CN `jarvis-rolesanywhere-ca`. Static at
  plan time: the policy check rejects unknown trust policies, and ci-apply may never edit
  a trust policy after creation. The trust anchor's id isn't known before it exists,
  hence `trust-anchor/*`, not the exact ARN.
- Sessions last 1 hour (`aws_signing_helper credential-process`, pinned by SHA-256).

Certificate renewal: inside the last 30 days a plan shows the server certificate being
replaced (same key). The apply writes it to SSM, and the server, still holding the old
valid one, installs it once it matches its key. No rebuild.

Upgrade path if more people or systems ever read state: the offline CA row above, with
a server-generated key and CSR (the role and the deny stay as they are).

### 5. Metadata guard (before any container)
`/etc/jarvis/metadata-guard.nft`, loaded by `jarvis-metadata-guard.service` (before the
network, Docker and cloudflared; `RequiredBy=docker.service`, so no guard means no Docker):
- `output` hook: `169.254.169.254` rejected unless the socket's uid is 0;
- `forward` hook: `169.254.169.254` dropped. Containers on bridge networks are routed,
  so this covers all of them, whatever uid they run as.

Its own `inet` table with base chains at priority `filter - 10`: a drop in any base chain
is final, whatever Docker's iptables-nft rules accept, and the file never flushes other
tables (Ubuntu's `/etc/nftables.conf` starts with `flush ruleset`, which would wipe
Docker's rules). That's the "or equivalent" to a `DOCKER-USER` rule, and it doesn't
depend on Docker's chain existing yet. Containers in the host network namespace would
pass as their own uid (0 for a root container); `jarvis-deploy` refuses
`network_mode: host`. Tested on Ubuntu 24.04's nft 1.0.9 in network namespaces: root
connects, uids 65534 and 10001 get `EHOSTUNREACH`, a routed "container" times out.

### 6. Tunnel token off user_data, secret rotated
The token now reaches the server through SSM (`host/tunnel_token`, written by the
apply); `jarvis-secrets` writes `/etc/cloudflared/tunnel.env` and restarts cloudflared
when it changes. The file stays on disk, so the tunnel and SSH come back after a reboot
even if AWS is unreachable. The secret is rotated in this change
(`tunnel_secret_generation = 2`, a `random_bytes` keeper; the tunnel is updated in place,
same id and DNS). Further rotations need no rebuild. user_data now holds only the
server's Roles Anywhere key.

### 7. Policy check covers all ways to make a principal
`policy/iam_trust.rego` now also rejects, on create or update: any provider outside an
allowlist (aws, random, tls, hcloud, cloudflare, builtin), any `aws_iam_*` type other than
roles and their policies (no users, access keys, identity providers), and types that create
principals without `aws_iam_role` (`aws_cloudformation_stack*`, `aws_cloudcontrolapi_resource`,
Service Catalog, SSO admin). A role trusting Roles Anywhere must pin the subject CN exactly
and `aws:SourceArn` to trust anchors. Trust policies may not name `Federated: "*"`, nor an
AWS principal outside this stack's account (taken from `data.aws_caller_identity` in the
plan; if the plan has none, every account principal is refused). Rego unit tests cover
each rule.

### 8. Rebuilds
The server is stateless (code in git, secrets in SSM), so rebuilding it is safe:
`terraform apply -replace=module.vps.hcloud_server.this` locally, or the terraform workflow
run by hand on main with `replace_server` (same approval as any apply). `ignore_changes`
on `user_data` stays, so no plan rebuilds it by surprise.

## One-time steps for Eyal
1. Apply bootstrap (creates the parameters, denies CI reads of bootstrap state).
2. Create an SSH key and add it to jarvis-brain as a deploy key **with write access**,
   then put the private key in SSM: `aws ssm put-parameter --overwrite --type SecureString
   --name /jarvis/app/host/deploy_key --value "$(cat <key>)"`, and delete the local copy.
3. Put the app's values (`env/...`, names in `docs/app-contract.md`) the same way.
Nothing to do for the CA, the server key or the tunnel token.

## Accepted risks
- **The CA key and the server key are in envs/prod state**, which ci-plan (any PR on this
  repo) can read. Bounded by the source-IP deny: their credentials work only from the server.
- **The tunnel secret and the CA key live in state, readable by PR plans.** Whoever can open
  a PR whose plan runs can read the tunnel secret (`random_bytes`, and the token derived from
  it) and run a connector for the tunnel. Bounded by Access on `jarvis.<domain>` and ntfy's
  own auth, not by the IP deny; rotate with `tunnel_secret_generation`.
- **Trust uses `trust-anchor/*`:** a second trust anchor in this account whose CA issues
  `jarvis-1` with issuer CN `jarvis-rolesanywhere-ca` could assume the role. Creating a trust
  anchor takes ci-apply (an approved apply of reviewed code) or an admin; the IP deny still holds.
- **The deploy key can push**, and the server deploys what is on main. A compromised
  container holding the key (autosave) could push code that the server then builds and
  runs. It runs as containers that pass the unsafe-settings check, not on the host. That check is
  a guard against mistakes, not a boundary: assume a hostile `main` can get past it.
  Autosave pushes to main directly, so branch protection can't close this without changing
  autosave.
- **ntfy is public** (no Access). Its own auth must be deny-all (docs/app-contract.md).
- **First boot depends on AWS:** no tunnel token until Roles Anywhere works, so no SSH;
  break-glass is rescue mode. After the first fetch the token is cached on disk.
- **The role is replaced, not edited, if its trust policy ever changes** (ci-apply can't
  call `UpdateAssumeRolePolicy`).

## Cost
| Item | Monthly |
| - | - |
| IAM Roles Anywhere (no ACM PCA) | $0 |
| SSM Parameter Store, standard tier, standard throughput (12 parameters) | $0 |
| KMS `aws/ssm`: about 1,500 reads x 12 parameters ≈ 18k decrypts, inside the 20k free requests | $0 |
| CloudTrail: the extra management events, a few MB in S3 | < $0.01 |
| Server: unchanged CX23 + IPv4 (2 GB swap file for image builds instead of a bigger size) | $7.09 |
| **Total** | **$7.09** |
