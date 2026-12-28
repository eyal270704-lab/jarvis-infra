# The contract between the server and jarvis-brain

The one shared contract for M2 (ADR 0003), M3 (ADR 0004), M4 (ADR 0005), M5 (ADR 0006) and M7 (ADR 0007). jarvis-brain's `dashboard/DEPLOY.md` links
here instead of repeating it. A change on either side is a PR that edits this file first.

## The contract

| What | Value |
| - | - |
| Checkout (`APP_DIR`) | `/srv/jarvis-brain`, from `git@github.com:eyal270704-lab/jarvis-brain.git`, branch `main` |
| Owner of the checkout | `jarvis-app`, uid `10001`, gid `10001` |
| Compose file | `deploy/compose.yaml`; relative paths in it resolve from `deploy/` (so the repo root is `..`) |
| Compose project | `jarvis` |
| Run as | `user: "${APP_UID}:${APP_GID}"`; build the image with that uid/gid |
| Env files (`ENV_DIR`) | `/run/jarvis/env/<group>.env`, one per SSM group, for `env_file:` (compose reads them on the host; never mount them) |
| Secret files (`SECRETS_DIR`) | `/run/jarvis/secrets/`: `deploy_key` (0400, uid 10001), `github_known_hosts` (0444) |
| Published ports | dashboard `127.0.0.1:7777:7777`, ntfy `127.0.0.1:2586:2586` |
| Redeploy on changes under | `deploy dashboard scripts` (not the vault), a secret, or `compose.env` |

### compose.env
`/etc/jarvis/compose.env`, passed with `--env-file`, so a `.env` in the repo is ignored.
These are the only variables the compose file can interpolate:

| Variable | Value |
| - | - |
| `APP_UID` | `10001` |
| `APP_GID` | `10001` |
| `APP_DIR` | `/srv/jarvis-brain` |
| `ENV_DIR` | `/run/jarvis/env` |
| `SECRETS_DIR` | `/run/jarvis/secrets` |

Anything that changes at runtime (`JARVIS_PHONE_ALERTS`, for one) is an SSM value in an
env group, not a compose variable.

### SSM groups
All SecureString under `/jarvis/app/`, checked every 6 hours and at boot (only changed values are decrypted; `jarvis-secrets --force` decrypts all). A value
still reading `placeholder...` counts as unset and is left out of its file.

| SSM name | Lands in | Used by |
| - | - | - |
| `env/app/JARVIS_NTFY_TOKEN` | `${ENV_DIR}/app.env` | dashboard, loops |
| `env/app/JARVIS_NTFY_TOPIC` | `${ENV_DIR}/app.env` | dashboard, loops |
| `env/app/JARVIS_ACCESS_EMAILS` | `${ENV_DIR}/app.env` | dashboard (refuses to start without it) |
| `env/app/JARVIS_PHONE_ALERTS` | `${ENV_DIR}/app.env` | loops; created as `0`, set to `1` at cutover |
| `env/claude/CLAUDE_CODE_OAUTH_TOKEN` | `${ENV_DIR}/claude.env` | `claude-jobs` only (headless `claude -p`); **never `claude-rc`** (the server refuses to start with it in its env), never the dashboard |
| `env/claude-rc/JARVIS_RC` | `${ENV_DIR}/claude-rc.env` | `claude-rc`, `claude-jobs`; runtime switch, created as `0` (idle), set to `1` after the one-time login |
| `env/claude-rc/JARVIS_NTFY_TOKEN` | `${ENV_DIR}/claude-rc.env` | `claude-rc`, `claude-jobs`: a publish-only ntfy token (ACL `jarvis-claude:<topic>:wo`), not the `jarvis` one |
| `env/ig/IG_TOKEN` | `${ENV_DIR}/ig.env` | only the Instagram job; never the dashboard |
| `env/ntfy/NTFY_AUTH_USERS` | `${ENV_DIR}/ntfy.env` | ntfy: `user:bcrypt-hash:role`, comma-separated |
| `env/ntfy/NTFY_AUTH_TOKENS` | `${ENV_DIR}/ntfy.env` | ntfy: `user:token:label`, comma-separated |
| `env/ntfy/NTFY_AUTH_ACCESS` | `${ENV_DIR}/ntfy.env` | ntfy ACL: `user:topic:permission` (`rw`, `ro`, `wo`, `deny`), e.g. `jarvis:<topic>:rw,phone:<topic>:ro` |
| `env/wa/WA_PILL_TO` | `${ENV_DIR}/wa.env` | wa-pill only: the recipient, international digits |
| `env/wa/WA_OWNER_PHONE` | `${ENV_DIR}/wa.env` | wa-pill only: Eyal's number (pairing code, test sends) |
| `env/wa/WA_PILL_SEND` | `${ENV_DIR}/wa.env` | wa-pill only; created as `0` (dry run), set to `1` at the M3 cutover |
| `env/pcbridge/BRIDGE_CERT_B64` | `${ENV_DIR}/pcbridge.env` | `pcbridge` only: its Roles Anywhere certificate, PEM base64 on one line (public). Written by the `envs/prod` apply, renewed with it |
| `env/pcbridge/BRIDGE_KEY_B64` | `${ENV_DIR}/pcbridge.env` | `pcbridge` only: its private key, PEM base64 on one line. Written by the `envs/prod` apply |
| `env/pcbridge/BRIDGE_ANCHOR_ARN` | `${ENV_DIR}/pcbridge.env` | `pcbridge`: trust anchor ARN for `aws_signing_helper` (not secret). Written by the apply |
| `env/pcbridge/BRIDGE_PROFILE_ARN` | `${ENV_DIR}/pcbridge.env` | `pcbridge`: Roles Anywhere profile `jarvis-pcbridge` (not secret). Written by the apply |
| `env/pcbridge/BRIDGE_ROLE_ARN` | `${ENV_DIR}/pcbridge.env` | `pcbridge`: role `jarvis-infra-pc-bridge` (not secret). Written by the apply |
| `env/pcbridge/PC_QUEUE_URL` | `${ENV_DIR}/pcbridge.env` | `pcbridge`: URL of the queue `jarvis-pc-jobs`. Written by the apply |
| `env/pcbridge/PC_MEDIA_BUCKET` | `${ENV_DIR}/pcbridge.env` | `pcbridge`: bucket `jarvis-media-<account>`. Written by the apply |
| `env/pcbridge/PC_BRIDGE` | `${ENV_DIR}/pcbridge.env` | `pcbridge`; runtime switch, created as `0` (idle), set to `1` after the PC worker is installed. Set by hand |
| `env/pcbridge/PC_DLQ_DRAIN` | `${ENV_DIR}/pcbridge.env` | `pcbridge`; runtime switch, created as `0`. `1`: the bridge records each dead-letter message under `.jarvis/pc/dead` and deletes it. Set by hand, after the bridge role's grant is applied |
| `env/agent/AGENT_CERT_B64` | `${ENV_DIR}/agent.env` | `agentbridge` only: its Roles Anywhere certificate, PEM base64 on one line (public). Written by the `envs/prod` apply, renewed with it |
| `env/agent/AGENT_KEY_B64` | `${ENV_DIR}/agent.env` | `agentbridge` only: its private key, PEM base64 on one line. Written by the `envs/prod` apply |
| `env/agent/AGENT_ANCHOR_ARN` | `${ENV_DIR}/agent.env` | `agentbridge`: trust anchor ARN for `aws_signing_helper` (not secret). Written by the apply |
| `env/agent/AGENT_PROFILE_ARN` | `${ENV_DIR}/agent.env` | `agentbridge`: Roles Anywhere profile `jarvis-agent` (not secret). Written by the apply |
| `env/agent/AGENT_ROLE_ARN` | `${ENV_DIR}/agent.env` | `agentbridge`: role `jarvis-infra-jarvis-agent` (not secret). Written by the apply |
| `env/agent/AGENT_RUNTIME_ARN` | `${ENV_DIR}/agent.env` | `agentbridge`: ARN of the AgentCore Runtime `jarvis_researcher`. A placeholder (read as unset) until `AGENT_PACKAGE_KEY` is set |
| `env/agent/AGENT_GATEWAY_URL` | `${ENV_DIR}/agent.env` | `agentbridge`: URL of the AgentCore Gateway `jarvis-vault`. Written by the apply |
| `env/agent/AGENT_VECTOR_BUCKET` | `${ENV_DIR}/agent.env` | `agentbridge`: S3 Vectors bucket `jarvis-vault-vectors`. Written by the apply |
| `env/agent/AGENT_VECTOR_INDEX` | `${ENV_DIR}/agent.env` | `agentbridge`: S3 Vectors index `vault-notes`. Written by the apply |
| `env/agent/AGENT_BRIDGE` | `${ENV_DIR}/agent.env` | `agentbridge`; runtime switch, created as `0` (idle), set to `1` after the first paid run is quoted and approved. Set by hand |
| `host/deploy_key` | `${SECRETS_DIR}/deploy_key` | git on the host; autosave through a compose `secrets:` entry |
| `host/tunnel_token` | `/etc/cloudflared/tunnel.env` | cloudflared only |
| `host/client_cert` | `/etc/jarvis/pki/client.crt` | Roles Anywhere renewals only |

The app refuses `ANTHROPIC_API_KEY` (it would bill the API), so there is none.

- **A new secret:** a PR adding it to `app_parameters` in `bootstrap/variables.tf`; Eyal
  applies bootstrap and sets the value with `aws ssm put-parameter --overwrite`. A new
  group `env/<group>/` gives a new file `${ENV_DIR}/<group>.env`. Give a secret its own
  group when not every service should see it.
- Values can't contain newlines or single quotes (they are written as `NAME='value'`,
  which compose reads literally, `$` included). Multi-line secrets go under `host/` with
  their own file, which is an infra change.

## The repo
- The server fast-forwards `main` every 2 minutes, under `.git/jarvis-git.lock`
  (the `mkdir` lock of `scripts/git-lock.sh`). Anything in a container that runs git on
  this checkout must take the same lock. Local commits are never rewritten: pushing them
  is autosave's job.
- A redeploy is `docker compose up -d --build --remove-orphans`. Keep Dockerfiles under
  one of the watched paths. Until `deploy/compose.yaml` exists the server just waits.
- Images are built on the server. Base images come from Docker Hub; nothing is pushed anywhere.
- Autosave's git: `GIT_SSH_COMMAND` with the deploy key and `UserKnownHostsFile` pointing
  at `github_known_hosts`, both from `${SECRETS_DIR}` as compose `secrets:`.

## State on the server (M3, M4, M5)
The server is no longer stateless. Two services keep state a rebuild loses (pcbridge only has files under the checkout):

| Service | Volume | Holds | Lost on rebuild means |
| - | - | - | - |
| wa-pill | named volume `wa-auth` at `/data` | Baileys linked-device creds, the daily send markers | a WhatsApp relink (pairing code from the dashboard, ~1 min) |
| claude-rc | named volume `claude-home` at `/home/jarvis` | the claude.ai login (`.credentials.json`, 0600), workspace trust | a Claude re-login over SSH (~3 min); the login refreshes itself, so it can't live in SSM |
| ntfy | named volume `ntfy-data` | cache and auth db, rebuilt from `env/ntfy/` | nothing |
| tech-services | named volume `bus-data` at `/data` | the bus timetable cache, Web Push keys, waiting leave-now alerts | one slow first bus search; phones subscribe again |
| bus-staging | named volumes `bus-staging-build` (also on gh-runner) and `bus-staging-data` | the staging builds; staging's own cache, keys and alerts | staging shows "no build yet" until the next run of bus-staging.yml |
| pcbridge (M5) | none: bind `APP_DIR/.jarvis/pc` (gitignored) | unsent `outbox/`, `sent/`, `rejected/`, `presign/`, `queue.json`, `pc-health.json` | jobs still in `outbox/` (the queue itself, in SQS, is unaffected) |

wa-pill runs as `10001`, on its own network `wa` (egress to WhatsApp only, never `ntfy` or
`default`), with `env_file: ${ENV_DIR}/wa.env` (`required: false`), and binds only
`APP_DIR/.jarvis/wa` (status, requests, `send.log`), not the whole checkout. Exactly one
container may hold the `wa-auth` creds: a second socket with the same creds kicks the first.

## Claude on the server (M4)
Two containers from one image (`deploy/claude/`), because Remote Control and headless jobs
need different credentials:

| Service | Runs | Auth | Env files |
| - | - | - | - |
| `claude-rc` | `claude remote-control --name "Jarvis"` in a restart loop | full `claude auth login`, in volume `claude-home` | `claude-rc.env` only |
| `claude-jobs` | the CEO dispatch tick and the `bg.py` queue (`claude -p`) | the setup-token | `claude.env` + `claude-rc.env` |

- Both run as `10001`, read-only root, `cap_drop: ALL`, bind `APP_DIR`, on their own
  egress-only network **`claude`** (never `ntfy`, `wa` or `default`).
- **No deploy key, no docker socket, no `app.env`, no `ntfy.env`, no `wa.env`, no
  `/etc/jarvis/pki`.** `land.sh` merges locally under `.git/jarvis-git.lock`; the `autosave`
  container pushes. Pushes to the phone go to the public ntfy URL with the publish-only
  token in `claude-rc.env`.
- **Runtime switch:** `JARVIS_RC=0` makes `claude-rc` idle (heartbeat only); flip to `1`,
  then `jarvis-secrets` and `jarvis-deploy`. Rollback is the reverse, with no rebuild.
- **Forbidden env vars** (the deploy check or the services refuse them):
  `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` and `CLAUDE_CODE_DISABLE_FEATURE_FLAGS` (each
  disables Remote Control), and `ANTHROPIC_API_KEY` (the Pro plan is the only billing path).
- `tty: true` and `stdin_open: true` are allowed (first-run prompts, `exec -it` login).

## PC edge worker (M5)
The server queues Chrome and render jobs for the laptop; the laptop drains them when it is
awake; results go to S3. Why and what was rejected: ADR 0006. AWS side: `modules/aws_media`
(bucket `jarvis-media-<account>`), `modules/aws_queue` (`jarvis-pc-jobs` + `jarvis-pc-jobs-dlq`)
and `modules/aws_pc_identity` (the two identities below).

### The `pcbridge` container
The only server-side AWS client for this, because no other container may hold AWS credentials.
A Claude session never calls SQS: it writes a file under `.jarvis/pc/` and the bridge
validates and sends it.

| Item | Contract |
| - | - |
| Service / network | `pcbridge`, own egress-only network **`pcbridge`** (never `ntfy`, `wa`, `claude` or `default`) |
| Run as | `10001`, read-only root, `cap_drop: ALL`, `no-new-privileges`, `init`, `mem_limit: 256m` |
| Env | `env_file: ${ENV_DIR}/pcbridge.env` only (`required: false`). Never `app.env`, `claude*.env`, `wa.env`, `ntfy.env`, the deploy key or the Docker socket |
| Mounts | `APP_DIR` read-only, plus `APP_DIR/.jarvis/pc` read-write; both under the host-path allowlist. `/etc/jarvis/pki` is not mounted: the bridge has its own key from `pcbridge.env` |
| AWS | `aws_signing_helper credential-process` with `BRIDGE_CERT_B64`, `BRIDGE_KEY_B64`, `BRIDGE_ANCHOR_ARN`, `BRIDGE_PROFILE_ARN`, `BRIDGE_ROLE_ARN`; region `eu-central-1` is a constant in the compose file. 1-hour sessions |
| Switch | `PC_BRIDGE=0`: the container idles and keeps its heartbeat. `1`: it works. Rollback is `0`, then `jarvis-secrets` and `jarvis-deploy`, no rebuild |
| Files (all under `.jarvis/pc/`) | `outbox/<id>.json` (written by a session), `sent/`, `rejected/`, `presign/req/` and `presign/res/`, `queue.json`, `pc-health.json` |

Loop: every 5 s validate and send each `outbox/*.json` (schema version 1, at most 8 KB,
`kind` in `chrome` or `render`, `profile` in `chrome` or `vault`, `budget` at most 4, at most
6 jobs an hour, no path tricks), then move it to `sent/`; every 60 s read both queues'
counters and `state/pc-health.json`, then write `queue.json`; on a `presign/req/*` write a
1-hour GET URL for a key under `renders/` or `ig/` into `presign/res/`; daily 03:30 a
`git bundle` of the vault to `backup/`. The queue message and the status object are defined in the
app PR (`scripts/pcq.py`). The status object's key is **`state/jobs/<job-id>.json`** (the PC writes
it, the bridge reads it, it expires after 14 days). A GET of a key that isn't there yet answers 404
(the bridge may list `state/`, `renders/` and `ig/`), so the bridge treats 404 as "not yet" and
403 as a fault.

**Pushes:** the PC has no ntfy identity (Q-185). "Job started" and "render ready" pushes come
from the server side. `pcbridge.env` carries no ntfy token, so how the push is sent is for the
app PR to settle (a publish-only token as `env/pcbridge/JARVIS_NTFY_TOKEN`, which needs a
bootstrap PR, or the loops container pushing from status files).

### The two identities
Both are IAM Roles Anywhere under the one CA and trust anchor of the server (`jarvis-jarvis-1`),
sessions 1 hour, permissions boundary `jarvis-infra-ci-workload-boundary`, trust pinned to this
account's trust anchors, issuer CN `jarvis-rolesanywhere-ca` and exactly one subject CN.

| | PC | Bridge |
| - | - | - |
| Where | Eyal's laptop, scheduled task "Jarvis PC Worker" | `pcbridge` container on jarvis-1 |
| Role / profile | `jarvis-infra-jarvis-pc` / `jarvis-jarvis-pc` | `jarvis-infra-pc-bridge` / `jarvis-pcbridge` |
| Certificate CN | `jarvis-pc` | `jarvis-pcbridge` |
| Private key | made on the PC, non-exportable, Windows store; Terraform signs only its CSR (`PC_CSR_PEM`) | made by Terraform; in state, SSM and `pcbridge.env` |
| SQS | `jarvis-pc-jobs`: `ReceiveMessage`, `DeleteMessage`, `ChangeMessageVisibility`, `GetQueueAttributes` | `SendMessage` on `jarvis-pc-jobs` only; `GetQueueAttributes` on it and on the DLQ; `ReceiveMessage`, `DeleteMessage` on the DLQ only (clears dead messages) |
| S3 `jarvis-media-<account>` | write (and abort multipart): `renders/*`, `ig/*`, `state/pc-health.json`, `state/jobs/*`; read and delete `ig/*` | write (and abort multipart): `backup/*`; read: `state/pc-health.json`, `state/jobs/*`, `renders/*`, `ig/*`; list `state/`, `renders/`, `ig/` |
| Network pin | none (the laptop roams) | denied off the server's IPs for everything except `s3:GetObject`, so presigned URLs work from the phone |
| Nothing else | no SSM, EC2, IAM, ntfy | no SSM, EC2, IAM, no read of the jobs queue's messages (only the DLQ's) |

The bucket is private (public access blocked, ACLs off, SSE-S3, TLS only): nothing is served
by it, only presigned URLs. Prefixes: `ig/` 1 day, `renders/` 14 days, `backup/` 30 days,
`state/jobs/` 14 days, `state/pc-health.json` no expiry; incomplete multipart uploads abort after 2 days.

Presigned URLs from role credentials die with the role session, so a push links to the
dashboard (`/media/<id>`, behind Access), and every tap gets a fresh 1-hour URL from the
bridge. Only Instagram images are signed by the PC itself (15 minutes, fetched once).

## Agent bridge (M7, stages 7.4 and 7.5)
Research runs on AgentCore and semantic search on S3 Vectors. Why this credential path and
what was rejected: ADR 0007. AWS side: `modules/aws_agent_identity`, `modules/aws_agentcore`,
`modules/aws_s3_vectors`.

| Item | Contract |
| - | - |
| Service / network | `agentbridge`, own egress-only network **`agentbridge`** (never `ntfy`, `wa`, `claude`, `pcbridge` or `default`) |
| Run as | `10001`, read-only root, `cap_drop: ALL`, `no-new-privileges`, `init`, `mem_limit: 256m` |
| Env | `env_file: ${ENV_DIR}/agent.env` only (`required: false`). Never another env file, the deploy key or the Docker socket. No Claude container holds these credentials: a session writes a request file, the bridge validates it and calls AWS |
| AWS | `aws_signing_helper credential-process` with `AGENT_CERT_B64`, `AGENT_KEY_B64`, `AGENT_ANCHOR_ARN`, `AGENT_PROFILE_ARN`, `AGENT_ROLE_ARN`; region `eu-central-1` is a constant in the compose file. 1-hour sessions |
| Identity | Roles Anywhere certificate CN `jarvis-agent`, profile `jarvis-agent`, role `jarvis-infra-jarvis-agent`, same CA and trust anchor as the server |
| Allowed | `bedrock:InvokeModel` and `InvokeModelWithResponseStream` on Nova Lite (the `eu.amazon.nova-lite-v1:0` profile and its models) and Titan Text Embeddings V2; `bedrock-agentcore:InvokeAgentRuntime` and `StopRuntimeSession` on the one runtime (once it exists); `s3vectors:PutVectors`, `GetVectors`, `QueryVectors`, `ListVectors`, `DeleteVectors`, `GetIndex` on the one index |
| Network pin | every call denied off the server's IPs (as for `jarvis-1`) |
| Nothing else | no SSM, no other S3, no IAM, no Lambda, no other model |
| Switch | `AGENT_BRIDGE=0`: the container idles and keeps its heartbeat. `1`: it works. Rollback is `0`, then `jarvis-secrets` and `jarvis-deploy`; to cut it off from AWS, disable the Roles Anywhere profile `jarvis-agent` |

Fixed names the app can rely on (not secret): region `eu-central-1`; AgentCore Runtime
`jarvis_researcher` (endpoint `DEFAULT`); Gateway `jarvis-vault`; vector bucket
`jarvis-vault-vectors`, index `vault-notes` (float32, 1024 dimensions, cosine; vector key =
note path; metadata `path`, and `excerpt` which is not filterable); model `eu.amazon.nova-lite-v1:0`
(passed to the runtime as `MODEL_ID`, with `GATEWAY_URL`); embeddings `amazon.titan-embed-text-v2:0`.

The runtime's sessions end after 60 s idle and 10 minutes in all (the AWS defaults are 15
minutes and 8 hours). These are cost caps, not the only ones: runs a day, tokens and a dollar
ledger are the app's (ADR 0007). The runtime runs as its own execution role (logs, Nova Lite,
Titan V2, the gateway, read-only on the index); it exists only once the app's code zip is named
(`AGENT_PACKAGE_KEY`), so the first apply makes the identity, the gateway, the index and the zip bucket.
The Gateway has no targets yet: what serves the read-only vault tools is for the app to decide.

## Docker control (dock)
No container gets the Docker socket (ADR 0003). When Jarvis needs to see or restart a
service, a session runs jarvis-brain's `scripts/dock.py`, which writes a request file; the
host's `jarvis-dock` (root, `files/jarvis-dock.py`) answers it.

| Item | Contract |
| - | - |
| Request | `APP_DIR/.jarvis/dock/req/<id>.json`, `<id>` = `YYYYMMDD-HHMMSS-<8 hex>`: `{"id", "action": "ps"\|"logs"\|"restart", "service", "tail", "by", "at"}`, at most 4 KB, written atomically |
| Answer | `APP_DIR/.jarvis/dock/res/<id>.json`: `{"id", "ok", "error"?}` plus `services` (ps: `service`, `state`, `status` for each allowed service, `absent` if none), `log` (logs) or `restarted` (restart). The app reads and deletes it |
| Services | `claude-jobs`, `dashboard`, `loops`, `pcbridge`, `agentbridge`, `ntfy`. Never `claude-rc`, `wa-pill` or `tech-services`. Same list as `SERVICES` in `dock.py`; a change needs both repos |
| Docker calls | containers found by the compose labels (project `jarvis` + service), never by name. Only `docker ps`, `docker logs --tail N --timestamps` (N clamped to 1-500, answer capped at 256 KB) and `docker restart -t 10`. Never exec, run, rm, pull, build or compose up |
| Limits | one restart per service per 2 minutes; 20 requests a pass; requests older than 2 minutes are dropped unanswered |
| Wake-up | `jarvis-dock.path` on `req/`, plus `jarvis-dock.timer` every 15 s as backup |

A request is untrusted input: any container that binds the checkout can write one. So, as
with `deploy.json`, root never opens a file in the checkout: claiming, reading and the answer
run as the app user (`runuser`, with a timeout), and root only parses the JSON that comes back.
A request is claimed by renaming it to `req/.taken-<id>.json`, so one the app has withdrawn
(`dock.py` deletes `req/<id>.json` when its wait runs out) is never acted on, and none is acted
on twice. Symlinks, FIFOs, files over 4 KB and names that aren't `<id>.json` are skipped.
Root then checks the action, the service and `tail` again. What this hands the containers is
the power to restart, or read the logs of, the six services above: nothing on the host.

## Ports
Publish on loopback; cloudflared on the host is the only client.

| Service | Publish | Public URL | Access |
| - | - | - | - |
| dashboard | `127.0.0.1:7777:7777` | `https://jarvis.<domain>` | Cloudflare Access (owner only) |
| ntfy | `127.0.0.1:2586:2586` (ntfy listens on `:2586`) | `https://ntfy.<domain>` | **none**: ntfy's own auth |
| site (Tech Services landing page) | `127.0.0.1:3100:<container port>` | `https://services.<domain>` | None: public static page, no secrets |
| saga-demo (client preview, fake data) | `127.0.0.1:3101:3101` | `https://demo-saga.<domain>` | Cloudflare Access (owner + `DEMO_SAGA_EMAILS`, this host only) |
| edu-demo (education platform, teacher demo, invented data) | `127.0.0.1:3103:3103` | `https://demo-edu.<domain>` | Cloudflare Access (owner only) |
| bus-staging (a bus app branch being tried) | `127.0.0.1:3102:3102` | `https://bus-staging.<domain>` | Cloudflare Access (owner only) |

Docker's default bind address on this server is 127.0.0.1, so `"7777:7777"` also stays local.

No Access Bypass or service-token path to the dashboard until it verifies the
`Cf-Access-Jwt-Assertion` JWT itself (ADR 0003, Edge): the email header alone is forgeable
from inside the compose network.

## ntfy
Public hostname, so its own auth is the only lock:
`NTFY_AUTH_DEFAULT_ACCESS=deny-all`, `NTFY_BEHIND_PROXY=true`,
`NTFY_BASE_URL=https://ntfy.<domain>`, `NTFY_UPSTREAM_BASE_URL=https://ntfy.sh` (iOS
instant delivery), users, ACL and tokens from `env/ntfy/`.

## Refused
`jarvis-deploy` won't start a compose file with any of these, because they would undo
the metadata guard or hand a container the host (and the server's AWS key):
`privileged: true`; `network_mode: host`; `pid`, `ipc` or `userns_mode: host`;
`cap_add` of `ALL`, `SYS_ADMIN`, `SYS_MODULE`, `SYS_PTRACE`, `SYS_RAWIO`, `DAC_READ_SEARCH`,
`NET_ADMIN`, `BPF`; `devices`; named volumes with `driver_opts`.

Host paths are an allowlist, checked after `realpath` (so no `..` and no symlinks out):
- bind mounts: only `APP_DIR` (`/srv/jarvis-brain`) and below. One exception: the service `postgres` may mount
  `/mnt/jarvis-brain-db`, the brain database's volume (that folder itself, not a path under it);
- `secrets:` and `configs:` with `file:`: `APP_DIR` and below, or `/run/jarvis/secrets/`.

Env files are not mounted at all: use `env_file:` with `${ENV_DIR}/<group>.env`. The check
is there to catch mistakes, not to stop a hostile commit on `main` (ADR 0003).

Also on by default: `no-new-privileges` for every container (a service that needs setuid
can set `security_opt: ["no-new-privileges:false"]`), logs capped at 3 x 10 MB per container.
Use `restart: unless-stopped`.

## Logs on the server
```bash
journalctl -u jarvis-deploy -u jarvis-secrets -u jarvis-dock -u cloudflared --since today
```
```bash
sudo docker compose -p jarvis ps
```
