# ADR 0004: WhatsApp on the server (M3)

- **Status:** proposed, 2026-12-01

## Context
wa-pill sends one WhatsApp message a day at 21:00 from Eyal's own account. Until M3 it ran
on his laptop: headless Chrome on WhatsApp Web, started by Task Scheduler. It failed on
about half the days in its first month, because the laptop was asleep, WhatsApp Web
logged out, a run hung, DNS wasn't up after wake, or the trigger kept a fixed UTC offset
across the DST change. M2 moved everything else to jarvis-1, so the laptop's link alerts
no longer reach the phone. wa-mentions, the other WhatsApp tool on the laptop, has been
unused since 2026-10-08 and holds a company's client data, so it stays off this server.

## Decisions

### 1. Baileys, not WhatsApp Web in Chromium, and not the Business API
- **Baileys** talks the WhatsApp multi-device protocol over a WebSocket, as a linked
  device. It needs no browser, so the image is small (~256 MB limit vs ~1 GB+ for Chromium),
  and it needs no `SYS_ADMIN` for a Chromium sandbox, which the deploy guard refuses anyway.
- **The WhatsApp Business (Cloud) API** is the official route, but it sends from a
  business number, needs Meta business verification and message templates, and costs per
  conversation. The message has to come from Eyal, so it's ruled out.
- **Risk accepted by Eyal (2026-12-01):** Baileys is unofficial, and a datacenter IP is a
  signal Meta can use. A ban would hit his personal account. The mitigations: one message
  a day to an existing chat, no presence updates or history sync, and exponential
  reconnect backoff. There is no re-pairing loop. If the account is ever restricted, he
  appeals to Meta.

### 2. One stateful container with a named volume
- The linked-device creds live in the named volume `wa-auth`, mounted at `/data`, and
  never in git, SSM or the vault. Only one process may hold them: a second socket with
  the same creds replaces the first.
- The server stops being stateless. A `replace_server` rebuild drops the volume
  (`backups = false`), so after a rebuild wa-pill needs a relink.
- **Not done:** a Hetzner Volume or a backup of the creds to S3. Relinking takes about a
  minute (point 3), rebuilds are rare, and a backed-up copy of the creds would be one
  more place an attacker could take over the linked device.

### 3. Relink with a pairing code, from the dashboard
A phone can't scan a QR code shown on its own screen. The dashboard asks wa-pill for a
pairing code instead (Baileys `requestPairingCode` for `WA_OWNER_PHONE`). Eyal then types
it in WhatsApp › Linked devices › Link with phone number. The QR stays as a fallback
for a laptop screen.

The dashboard and wa-pill talk through files in `APP_DIR/.jarvis/wa` (status and
requests), so wa-pill joins no network but its own `wa`.

**Why no Access JWT check for this endpoint:** a pairing code only links *our* daemon to
whichever phone types it in. Someone who sees the code can't use it to get into Eyal's
WhatsApp, and the creds never leave the volume. The precondition from ADR 0003 still
stands: verify the JWT before any Access Bypass or service-token path.

### 4. SSM group `env/wa`
- `WA_PILL_TO` and `WA_OWNER_PHONE` are personal data, so they live in their own group:
  only wa-pill's `env_file` reads them.
- `WA_PILL_SEND` starts at `0` (dry run).
- Cutover order: turn the laptop task off first, then set `WA_PILL_SEND` to `1`. Two
  senders could double the message.
- Cost: three more SecureString parameters is about 4,300 more KMS decrypts a month on the
  30-minute refresh. That's about $0.01 a month once past the 20k free tier.

### 5. No infra rebuild
wa-pill's code and Dockerfile live in jarvis-brain under `deploy/wa-pill/`, a path
`jarvis-deploy` already watches. The guard, firewall, `daemon.json`, IAM and the policy
rules need no change: a named volume without `driver_opts` and plain egress already pass.
The Hetzner firewall has no outbound rules, so WhatsApp's WebSocket and HTTPS endpoints
are reachable.

## Consequences
- The laptop no longer has to be awake at 21:00. The link watchdog runs in `loops` and
  pushes through the server's ntfy.
- A rebuild means a relink. README and `app-contract.md` say so.
- If WhatsApp changes its protocol, wa-pill breaks until Baileys is updated. The
  watchdog's "not open for 10 minutes" alert covers that case.
