# What the server gives jarvis-brain, and what it expects back

The infra side of M2 (ADR 0003). The app side documents its services in
`dashboard/DEPLOY.md` in jarvis-brain; where the two differ, change one of them in a PR.

## The repo
- Cloned to `/srv/jarvis-brain` from `git@github.com:eyal270704-lab/jarvis-brain.git`,
  branch `main`, owned by `jarvis-app` (uid/gid 10001).
- The compose file is **`compose.yaml` at the repo root**, project name `jarvis`.
  Until it exists the server just waits.
- The server fast-forwards `main` every 2 minutes, under `.git/jarvis-git.lock`
  (the `mkdir` lock of `scripts/git-lock.sh`). Anything in a container that runs git on
  this checkout must take the same lock. Local commits are never rewritten: pushing them
  is autosave's job.
- A redeploy (`docker compose up -d --build --remove-orphans`) happens when something
  under **`compose.yaml deploy dashboard scripts`** changes, or a secret, or the settings
  below. Notes in the vault don't redeploy. Keep Dockerfiles under one of those paths.
- Images are built on the server. Base images come from Docker Hub; nothing is pushed anywhere.

## Variables the compose file can use
From `/etc/jarvis/compose.env` (passed with `--env-file`, so a `.env` in the repo is ignored):

| Variable | Value |
| - | - |
| `APP_UID`, `APP_GID` | `10001`: run services as `user: "${APP_UID}:${APP_GID}"` |
| `APP_DIR` | `/srv/jarvis-brain`: mount it where the code expects the vault |
| `ENV_DIR` | `/run/jarvis/env` |
| `SECRETS_DIR` | `/run/jarvis/secrets` |

## Ports
Publish on loopback; cloudflared on the host is the only client.

| Service | Publish | Public URL | Access |
| - | - | - | - |
| dashboard | `127.0.0.1:7777:7777` | `https://jarvis.<domain>` | Cloudflare Access (owner only) |
| ntfy | `127.0.0.1:2586:80` | `https://ntfy.<domain>` | **none**: ntfy's own auth |

Docker's default bind address on this server is 127.0.0.1, so `"7777:7777"` also stays local.

## Secrets
All from SSM under `/jarvis/app/`, refreshed every 30 minutes and at boot. A value still
reading `placeholder...` counts as unset.

| SSM name | On the server | For |
| - | - | - |
| `host/deploy_key` | `${SECRETS_DIR}/deploy_key` (0400, uid 10001) | git on the host; mount it read-only into autosave |
| `host/tunnel_token` | `/etc/cloudflared/tunnel.env` | cloudflared only |
| `host/client_cert` | `/etc/jarvis/pki/client.crt` | Roles Anywhere renewals only |
| `env/app/<NAME>` | `NAME` in `${ENV_DIR}/app.env` | `env_file:` of dashboard, loops, autosave |
| `env/ntfy/<NAME>` | `NAME` in `${ENV_DIR}/ntfy.env` | `env_file:` of ntfy |

Names created today (bootstrap `app_parameters`): `env/app/CLAUDE_CODE_OAUTH_TOKEN`,
`env/app/NTFY_TOKEN`, `env/app/NTFY_TOPIC`, `env/app/IG_TOKEN`, `env/ntfy/NTFY_AUTH_USERS`,
`env/ntfy/NTFY_AUTH_TOKENS`. The app refuses `ANTHROPIC_API_KEY` (it would bill the API),
so there is none.

- **A new secret:** a PR adding it to `app_parameters` in `bootstrap/variables.tf`; Eyal
  applies bootstrap and sets the value with `aws ssm put-parameter --overwrite`. A new
  group `env/<group>/` gives a new file `${ENV_DIR}/<group>.env`.
- Values can't contain newlines or single quotes (they are written as `NAME='value'`,
  which compose reads literally, `$` included). Multi-line secrets go under `host/` with
  their own file, which is an infra change.
- GitHub's SSH host key for the autosave container: `/etc/jarvis/github_known_hosts`
  (mount it read-only and point `GIT_SSH_COMMAND` at it, with the deploy key).

## ntfy
Public hostname, so its own auth is the only lock:
`NTFY_AUTH_DEFAULT_ACCESS=deny-all`, `NTFY_BEHIND_PROXY=true`,
`NTFY_BASE_URL=https://ntfy.<domain>`, `NTFY_UPSTREAM_BASE_URL=https://ntfy.sh` (iOS
instant delivery), users and tokens from `env/ntfy/NTFY_AUTH_USERS` and `NTFY_AUTH_TOKENS`.

## Refused
`jarvis-deploy` won't start a compose file with any of these, because they would undo
the metadata guard or hand a container the host (and the server's AWS key):
`privileged: true`; `network_mode: host`; `pid`, `ipc` or `userns_mode: host`;
`cap_add` of `ALL`, `SYS_ADMIN`, `SYS_MODULE`, `SYS_PTRACE`, `SYS_RAWIO`, `DAC_READ_SEARCH`,
`NET_ADMIN`, `BPF`; `devices`; bind mounts of `docker.sock`, `/`, `/etc`, `/root`, `/boot`,
`/proc`, `/sys`, `/dev`, `/var/lib/docker`, `/var/lib/cloud`, `/run/jarvis/env`.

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
