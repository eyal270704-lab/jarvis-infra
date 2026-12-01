# The contract between the server and jarvis-brain

The one shared contract for M2 (ADR 0003) and M3 (ADR 0004). jarvis-brain's `dashboard/DEPLOY.md` links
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
All SecureString under `/jarvis/app/`, refreshed every 30 minutes and at boot. A value
still reading `placeholder...` counts as unset and is left out of its file.

| SSM name | Lands in | Used by |
| - | - | - |
| `env/app/JARVIS_NTFY_TOKEN` | `${ENV_DIR}/app.env` | dashboard, loops |
| `env/app/JARVIS_NTFY_TOPIC` | `${ENV_DIR}/app.env` | dashboard, loops |
| `env/app/JARVIS_ACCESS_EMAILS` | `${ENV_DIR}/app.env` | dashboard (refuses to start without it) |
| `env/app/JARVIS_PHONE_ALERTS` | `${ENV_DIR}/app.env` | loops; created as `0`, set to `1` at cutover |
| `env/claude/CLAUDE_CODE_OAUTH_TOKEN` | `${ENV_DIR}/claude.env` | only services that run Claude Code (M4); never the dashboard |
| `env/ig/IG_TOKEN` | `${ENV_DIR}/ig.env` | only the Instagram job; never the dashboard |
| `env/ntfy/NTFY_AUTH_USERS` | `${ENV_DIR}/ntfy.env` | ntfy: `user:bcrypt-hash:role`, comma-separated |
| `env/ntfy/NTFY_AUTH_TOKENS` | `${ENV_DIR}/ntfy.env` | ntfy: `user:token:label`, comma-separated |
| `env/ntfy/NTFY_AUTH_ACCESS` | `${ENV_DIR}/ntfy.env` | ntfy ACL: `user:topic:permission` (`rw`, `ro`, `wo`, `deny`), e.g. `jarvis:<topic>:rw,phone:<topic>:ro` |
| `env/wa/WA_PILL_TO` | `${ENV_DIR}/wa.env` | wa-pill only: the recipient, international digits |
| `env/wa/WA_OWNER_PHONE` | `${ENV_DIR}/wa.env` | wa-pill only: Eyal's number (pairing code, test sends) |
| `env/wa/WA_PILL_SEND` | `${ENV_DIR}/wa.env` | wa-pill only; created as `0` (dry run), set to `1` at the M3 cutover |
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

## State on the server (M3)
The server is no longer stateless. One service keeps state a rebuild loses:

| Service | Volume | Holds | Lost on rebuild means |
| - | - | - | - |
| wa-pill | named volume `wa-auth` at `/data` | Baileys linked-device creds, the daily send markers | a WhatsApp relink (pairing code from the dashboard, ~1 min) |
| ntfy | named volume `ntfy-data` | cache and auth db, rebuilt from `env/ntfy/` | nothing |

wa-pill runs as `10001`, on its own network `wa` (egress to WhatsApp only, never `ntfy` or
`default`), with `env_file: ${ENV_DIR}/wa.env` (`required: false`), and binds only
`APP_DIR/.jarvis/wa` (status, requests, `send.log`), not the whole checkout. Exactly one
container may hold the `wa-auth` creds: a second socket with the same creds kicks the first.

## Ports
Publish on loopback; cloudflared on the host is the only client.

| Service | Publish | Public URL | Access |
| - | - | - | - |
| dashboard | `127.0.0.1:7777:7777` | `https://jarvis.<domain>` | Cloudflare Access (owner only) |
| ntfy | `127.0.0.1:2586:2586` (ntfy listens on `:2586`) | `https://ntfy.<domain>` | **none**: ntfy's own auth |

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
- bind mounts: only `APP_DIR` (`/srv/jarvis-brain`) and below;
- `secrets:` and `configs:` with `file:`: `APP_DIR` and below, or `/run/jarvis/secrets/`.

Env files are not mounted at all: use `env_file:` with `${ENV_DIR}/<group>.env`. The check
is there to catch mistakes, not to stop a hostile commit on `main` (ADR 0003).

Also on by default: `no-new-privileges` for every container (a service that needs setuid
can set `security_opt: ["no-new-privileges:false"]`), logs capped at 3 x 10 MB per container.
Use `restart: unless-stopped`.

## Logs on the server
```bash
journalctl -u jarvis-deploy -u jarvis-secrets -u cloudflared --since today
```
```bash
sudo docker compose -p jarvis ps
```
