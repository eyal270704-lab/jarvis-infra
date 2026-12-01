# ADR 0005: Remote Control on the server (M4)

- **Status:** proposed, 2026-12-01

## Context
Until M4 the phone reaches Jarvis only through `claude remote-control` on Eyal's laptop,
so a sleeping laptop means no Jarvis. M4 runs an always-on Remote Control server named
"Jarvis" on jarvis-1 (the laptop becomes "Jarvis-PC") plus the background job runner. The
Claude CLI uses 300 to 500 MB per process, so this does not fit the 4 GB cx23 next to M3.

## Decisions

### 1. Full login for Remote Control, setup-token for jobs, so two containers
- The docs say a `claude setup-token` token can't start Remote Control sessions, and the
  server refuses to start with `CLAUDE_CODE_OAUTH_TOKEN` in its env. Remote Control needs a
  full `claude auth login`, which lives in `~/.claude/.credentials.json`, expires, and
  rewrites itself on refresh. That can't sit in SSM, so it lives in the named volume
  `claude-home`.
- Headless jobs (`claude -p`) work with the setup-token, which lasts a year and fits SSM.
- One container per credential: `claude-rc` (login, no token) and `claude-jobs` (token, no
  volume). A lapsed login then stops only Remote Control; jobs keep running. Env group
  `env/claude-rc/` is separate so `claude-rc` never receives the setup-token.

### 2. Rescale in place, with a guard against a replace
- `server_type` cx23 to cx33 is an update: the provider powers off, rescales, powers on and
  keeps the disk. `ignore_changes = [user_data, ssh_keys, image]` already prevents a
  replace, so `wa-auth` and `claude-home` survive.
- `keep_disk = true` keeps the 40 GB disk. A larger disk can't be shrunk, so the default
  `false` would make cx33 a one-way trip. Cost is +$3.50/mo ($6.49 to $9.99); the disk is free.
- The rescale must land **before** the Claude services deploy (memory budget).
- **Guard:** `policy/no_server_replace.rego` fails any plan with a `delete` on
  `module.vps.hcloud_server.this`, unless the apply job is a `workflow_dispatch` with
  `replace_server` (the workflow passes that as conftest data). A failing fixture and unit
  tests are in CI. A replace loses both volumes: a WhatsApp relink and a Claude login.

### 3. Blast radius and controls
- A session in `auto` mode on the server has a shell, the vault and the code, and the
  claude.ai connectors. The main risk is a prompt injection that writes code to the checkout,
  which autosave pushes and `main` redeploys. The same risk exists on the PC, but the server
  never sleeps.
- Controls: no docker socket, no deploy key, no `app.env`/`ntfy.env`/`wa.env`, no Roles
  Anywhere key (not mounted), `cap_drop: ALL`, no-new-privileges, read-only root, the
  metadata endpoint blocked (M2), own network `claude`, deny rules in a server settings
  file, the deploy guard's refuse list, Access in front of the dashboard and SSH, git
  history for revert.
- Kill switches: `JARVIS_RC=0`; `docker compose stop claude-rc`; sign the device out at
  claude.ai (revokes the login).

### 4. Shared Pro quota
The PC, the server and jobs share one Pro subscription quota. No API key is used
(`ANTHROPIC_API_KEY` is refused). If the quota runs short: lower `--capacity`, or route jobs
elsewhere (M6).

### 5. Transcripts are stored at Anthropic
While connected, Remote Control stores session transcripts at Anthropic; execution stays on
jarvis-1. This is the same as the laptop today.

### 6. Phone pushes
The Claude containers push through the public ntfy URL with their own publish-only token
(`env/claude-rc/JARVIS_NTFY_TOKEN`, ACL `wo`), never joining the `ntfy` network.

## Consequences
- The server now has two stateful volumes. A rebuild needs a WhatsApp relink and a Claude login.
- The login is renewed over SSH when it expires (a push warns 3 days before).
- Forbidden env vars in these containers: `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC`,
  `CLAUDE_CODE_DISABLE_FEATURE_FLAGS` (each disables Remote Control), `ANTHROPIC_API_KEY`.
- Firewall, IAM, Roles Anywhere and the deploy guard are unchanged.
