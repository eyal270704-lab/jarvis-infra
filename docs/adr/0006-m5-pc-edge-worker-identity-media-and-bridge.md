# ADR 0006: PC edge worker: identity, media bucket and the bridge (M5)

- **Status:** proposed, 2026-12-02

## Context
Until M5 a request on the server that needs Chrome or a render dies with "run it on
Jarvis-PC", and Instagram carousels go out through a Tailscale Funnel opened on the laptop
for a few minutes. M5 lets the server queue PC work (SQS `jarvis-pc-jobs`), lets the PC drain
it when it is awake, and keeps results in a private S3 bucket (`jarvis-media-<account>`:
`ig/`, `renders/`, `backup/`, `state/`: `pc-health.json` and `jobs/<job-id>.json`) that the phone and Instagram reach through
presigned URLs.

The queue and the bucket are `modules/aws_queue` and `modules/aws_media`. This ADR is about
who may use them, from where, and with what credentials. Contract for the app side:
`docs/app-contract.md`, "PC edge worker (M5)".

## Decisions

### 1. The PC's credential: Roles Anywhere, with a CSR flow
| Option | Verdict |
| - | - |
| **A. Roles Anywhere certificate, CSR flow, key non-exportable in the Windows store** | **Chosen.** A workload identity: no browser login, 1-hour sessions, the same pattern as the server (ADR 0003), and the key never leaves the laptop. |
| B. IAM Identity Center SSO profile (a `JarvisPcWorker` permission set) | A human identity. An unattended daemon dies when the SSO session ends and a browser login brings it back. Right for Eyal's admin work, wrong for a worker. |
| C. IAM user with an access key | A long-lived key on disk. CI is also denied creating one (`DenyNewTrustAndLongLivedCreds`), and the policy check refuses `aws_iam_user` and `aws_iam_access_key`. Rejected. |

Cost of A: `aws_signing_helper.exe` (official AWS download, SHA-256 checked, installed by
Eyal) and a certificate renewal by CSR every 12 months.

- Same trust anchor (`jarvis-jarvis-1`) and same CA (`jarvis-rolesanywhere-ca`) as the
  server: no second CA. `modules/aws_vps_identity` now exposes the CA certificate, its
  CN and (sensitive) its key as outputs, and `modules/aws_pc_identity` signs with them.
- Role `jarvis-infra-jarvis-pc`, profile `jarvis-jarvis-pc` (3600 s), trust: this account's
  trust anchors, subject CN `jarvis-pc`, issuer CN `jarvis-rolesanywhere-ca`.
- **No IP pin**: the laptop roams. What replaces it: a key that can't be exported from the
  Windows store, 1-hour sessions, and a role that can only touch the one queue and four
  media prefixes (below). CloudTrail (`jarvis-audit`) already records it.
- What the PC role may do: receive, delete and extend messages of `jarvis-pc-jobs`
  (`sqs:ReceiveMessage`, `DeleteMessage`, `ChangeMessageVisibility`, `GetQueueAttributes`);
  write `renders/*`, `ig/*`, `state/pc-health.json` and `state/jobs/*` (`s3:PutObject`,
  `s3:AbortMultipartUpload`); read and delete `ig/*` (`s3:GetObject`, `s3:DeleteObject`: it
  signs the 15-minute fetch URL for Instagram and deletes the images after the post).
  Permissions boundary `jarvis-infra-ci-workload-boundary`. Nothing else: no SSM, no EC2,
  no IAM, no ntfy.
- **The PC has no ntfy identity** (Q-185 was superseded on 2026-12-02: "we already have
  ntfy from the server"). The worker writes `state/jobs/<job-id>.json` (started, done, failed;
  expires after 14 days) and the server side sends the pushes. One less secret on the laptop and one less manual step.
- The PC's private key is created on the PC (`certreq`, non-exportable) together with a
  CSR. Terraform signs only the CSR (`tls_locally_signed_cert` with `cert_request_pem` from
  the variable `pc_csr_pem`; repo variable `PC_CSR_PEM` in CI). **The private key never
  touches Terraform state, SSM, git or CI logs.** Until a CSR is given, the role and the
  profile exist and no certificate is signed.
- Renewal: inside the last 30 days a plan shows the certificate replaced (same CSR, same key); Eyal
  runs `certreq -accept` on the new one. Revocation: disable the Roles Anywhere profile
  `jarvis-jarvis-pc` (console or CLI today; `enabled = false` in the module), or revoke the
  certificate.

### 2. The media signer is its own identity: the bridge (`jarvis-pcbridge`)
A presigned URL is not authorised as "a link", it is authorised as the identity that signed
it, **evaluated from the requester's IP**. The server's role (`jarvis-infra-jarvis-1`) ends
in `DenyOffServer` (`NotIpAddress aws:SourceIp` = the server's IPs, ADR 0003), so a URL it
signed would be refused the moment the phone or Meta's fetcher opens it.

Also, a Claude session on the server can't call SQS or sign anything: no container has AWS
credentials, by contract (ADR 0003, ADR 0005). So M5 adds one container, `pcbridge`, with
its own narrow identity, delivered through the existing generic env-group mechanism
(`env/pcbridge/*`, no host change and no rebuild):

- Role `jarvis-infra-pc-bridge`, profile `jarvis-pcbridge` (3600 s), certificate CN
  `jarvis-pcbridge`, same issuer.
- Allows: `sqs:SendMessage` on the jobs queue only; `sqs:GetQueueAttributes` on both queues;
  `s3:PutObject` and `s3:AbortMultipartUpload` on `backup/*`; `s3:GetObject` on
  `state/pc-health.json`, `state/jobs/*`, `renders/*` and `ig/*`; `s3:ListBucket` on the
  bucket limited to the prefixes `state/`, `renders/` and `ig/` (never `backup/`). The last one
  exists so a key that isn't there yet (`pc-health.json` before the first heartbeat, a job
  status before the PC wrote it) answers 404, not 403: without `ListBucket` S3 hides the
  difference and the bridge couldn't tell "not yet" from "denied". The condition is
  `StringLikeIfExists`, because a plain GET carries no `s3:prefix`.
- **The deny is not the server's.** `DenyOffServerExceptPresignedGets` uses `NotAction:
  s3:GetObject`: every call except `s3:GetObject` is refused off the server's IPs, and
  `s3:GetObject` works from anywhere, which is exactly what a presigned GET needs. Calls AWS
  makes on our behalf (`aws:ViaAWSService`) are not denied, as for the server.
- Residual: a stolen bridge key can read `state/pc-health.json`, `state/jobs/*`, `renders/*`
  and `ig/*` from any IP. It can't queue a job, write a backup, read the jobs queue's messages or touch SSM. It can receive and delete DLQ messages (added with the dead-letter drain, jarvis-infra #33), which only empties dead jobs.
- The jobs queue's resource policy names the two roles (sender: bridge, consumer: PC) and
  denies non-TLS; the DLQ's policy denies non-TLS too and has no `Allow`. There is no `Allow`
  for any other principal and none with a `*` principal.

### 3. Presigned URLs die with the role session, so pushes link to the dashboard
S3 documents that a URL signed with role credentials expires when the role session expires,
whatever `ExpiresIn` says. Roles Anywhere sessions last 1 hour here. A render link in a
push that is opened tomorrow would be dead, and the render itself lives 14 days.

So the push carries a dashboard link, `https://jarvis.<domain>/media/<id>` (behind
Cloudflare Access), and each tap asks the bridge for a **fresh session and a fresh 1-hour
URL** (request and response files under `.jarvis/pc/presign/`). IG images are different:
they are fetched once, minutes after upload, so the PC signs a 15-minute URL itself
(`ig/*` read). Q-184 (this link design) is still waiting for Eyal's OK; it does not change
any resource in this PR.

CloudFront signed URLs would last longer, but add a distribution and a key pair for no gain
here.

### 4. Where each key lives, and why the bridge key may be in state
| Key | Made by | Lives in |
| - | - | - |
| CA key | Terraform (ADR 0003) | `envs/prod` state (S3, encrypted, versioned) |
| Server key | Terraform | state, then cloud-init (`user_data`) |
| **Bridge key** | Terraform (`aws_pc_identity`) | state, then SSM `env/pcbridge/BRIDGE_KEY_B64` (SecureString), then `pcbridge.env` (0600 root) on the server |
| **PC key** | the PC (`certreq`) | the Windows certificate store, non-exportable. **Never in state, SSM or git** |

Why the bridge key in state is acceptable: the CA key is already in the same state, so
anyone who can read the state can already mint a certificate for any CN, including the
bridge's, and no extra exposure is created by also holding the bridge key there. What
bounds the damage is not where the keys sit but what a certificate can do: the bridge role
is pinned to the server's IPs except for media reads (above). That is the argument of ADR
0003 for the server's own key, applied to a narrower role. The PC is different because its
role is **not** IP-pinned, so its key is the one asset worth keeping out of state.

Corollary: a CA signs any CSR it is handed, and Terraform can't read a request's subject
(no CSR parser without an external provider; the variable only checks the PEM header). So a
request for CN `jarvis-pcbridge` would come back as a bridge certificate. Chosen control: a
**CI step** in `terraform.yml`, in the `checks` and `apply` jobs, that runs `openssl req
-verify -subject` on the repo variable `PC_CSR_PEM` and fails unless the subject is exactly
`CN=jarvis-pc`. Next to it: only Eyal sets that variable, the plan shows the certificate being
added, and the roles' trust policies pin exact CNs, which `policy/iam_trust.rego` enforces
against an allowlist (below). **Residual:** the CI step doesn't run on an apply from Eyal's own
machine, where he is the one choosing the request anyway.

### 5. Policy check
`policy/iam_trust.rego`: a role that trusts Roles Anywhere must now also pin the issuer to
`jarvis-rolesanywhere-ca` (`StringEquals`, no looser operator beside it) and its subject CN
must be one of `jarvis-1`, `jarvis-pc`, `jarvis-pcbridge`. A new identity is a reviewed
change to that list. Unit tests cover both new CNs passing, and a wrong, foreign or
lookalike CN, a missing, wrong or loose issuer, failing. The bucket rule (public access
block and ACLs off on every S3 bucket) came with the media module.

### 6. Secrets handling
Eight new SSM names under `env/pcbridge/` (table in `docs/app-contract.md`), created by
bootstrap as placeholders (`PC_BRIDGE` as `0`) and written by the `envs/prod` apply with
`ssm_put_value`, like `host/tunnel_token`. Three of them are not in the first contract
list (`BRIDGE_ANCHOR_ARN`, `BRIDGE_PROFILE_ARN`, `BRIDGE_ROLE_ARN`): `aws_signing_helper`
needs them next to the certificate and the trust anchor's and profile's ARNs carry random
ids that exist only after the apply. They are not secret.

## Consequences
- A new container (`pcbridge`, app PR) and a new env group; no host change, no rebuild, no
  firewall change. The server, the existing role and the deploy guard are untouched.
- Eyal has tier-3 steps on the laptop (README step 8): install the helper, `certreq`,
  `certreq -accept`, the AWS profile. A yearly renewal of the PC certificate.
- Unverified until step 8 is done: `aws_signing_helper` reading the Windows store on this
  laptop, `certreq` making a non-exportable ECDSA key and CSR on this Windows build, and
  whether Meta's fetcher accepts an S3 presigned URL (`--image-host funnel` stays as the
  rollback for one release).
- An open point for the app PR: pushes for "job started" and "render ready" are sent by the
  server side, but `pcbridge.env` has no ntfy token. Either the bridge gets a publish-only
  one (a new `env/pcbridge/JARVIS_NTFY_TOKEN`, ACL `wo`, like `claude-rc`) or the loops
  container pushes from status files the bridge writes. Not decided here.
- The PC executes text written on the server (Q-183, accepted by Eyal): kind allowlist
  (`chrome`, `render`), the queue's IAM (only the bridge sends), at most 6 jobs an hour,
  the budget cap, a start push per job, and a `.jarvis/pc/paused` file. The Chrome profile
  is the sensitive asset; the residual risk is Eyal's to carry.

## Cost
SQS and Roles Anywhere $0, S3 about $0.2 to $0.5 a month in total (14 days of renders, 30 days of
bundles, about 9,000 PUTs a month); the bridge runs on the existing server. The S3 price is
from memory and is re-read from the pricing page before the apply.
