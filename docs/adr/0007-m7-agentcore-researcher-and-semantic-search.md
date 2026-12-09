# ADR 0007: AgentCore researcher and semantic search: credential path, caps and cost (M7, stages 7.4 and 7.5)

- **Status:** proposed, 2026-12-09

## Context
M7 adds a researcher that runs on Amazon Bedrock AgentCore (Nova Lite as the model) and a
semantic search over the vault (Titan Text Embeddings V2 into S3 Vectors, rebuilt from git;
never the source of truth). Decision D7 of the plan: at most $3 a month of AWS for both, on
top of today's bill. D8: the private areas the plan lists never go to AWS.
The server's containers have no AWS credentials: the `jarvis-1` role's key is root-only on
the host (ADR 0003), and that role also reads every secret under `/jarvis/app`.

## Decisions

### 1. The credential: a new Roles Anywhere identity `jarvis-agent`, held by one container
| Option | Verdict |
| - | - |
| **A. New certificate CN `jarvis-agent` under the same CA, own role, own env group, one `agentbridge` container** | **Chosen.** The `pcbridge` pattern (ADR 0006). 1-hour credentials, denied off the server's IPs, scoped to exactly M7's calls, no cost of its own. |
| B. Hand `jarvis-1` credentials to containers | Any container on that network could then read the SSM secrets. Breaks the rule that only the bridge holds AWS credentials. |
| C. IAM user access key in SSM | Never expires, works from anywhere unless an IP deny is added, needs rotation, and CI is denied creating one by design. Fallback only. |
| D. Bedrock API key | Bedrock only: no S3 Vectors, no AgentCore invoke. |
| E. AWS Private CA | About $400 a month: no (ADR 0003). |

A Claude session has a shell, so a credential inside its container could be read by an
injected prompt. The bridge only accepts a validated request file and calls AWS.

What a stolen certificate is worth: nothing off the server's IPs. From the server (an attacker
already root): invoke Nova Lite and Titan, invoke one runtime, use one vector index. The worst
case is spend, bounded by the caps below. Revoke by disabling the Roles Anywhere profile `jarvis-agent`.

### 2. Names (the app reads these)
Region `eu-central-1`. Runtime `jarvis_researcher`, Gateway `jarvis-vault`, vector bucket
`jarvis-vault-vectors`, index `vault-notes`, code bucket `jarvis-agent-package-<account>`, role
`jarvis-infra-jarvis-agent`, profile `jarvis-agent`, execution roles `jarvis-infra-agentcore-runtime`
and `jarvis-infra-agentcore-gateway`. The env group `env/agent/*` is in `docs/app-contract.md`.

### 3. The Runtime exists only once there is code to run
`CreateAgentRuntime` needs the zip, and the zip is built in jarvis-brain. So the first apply makes
the identity, the gateway, the index and the (empty) code bucket; the Runtime appears when the repo
variable `AGENT_PACKAGE_KEY` names an uploaded zip (the PC's CSR works the same way). The agent's
invoke permission is added to the identity at that moment, as a policy of its own. That second plan is not
"adds only": 3 to add (the Runtime, that policy, and the replaced `AGENT_RUNTIME_ARN` write), 0 to change, 1 to
destroy (the old trigger record of that SSM write; the parameter is overwritten, not deleted).

### 4. The Gateway has no targets yet
The read-only vault tools need a backend: a Lambda (code to package) or an MCP server reachable from
AWS. Neither exists, and D8 limits what may be exposed. The Gateway (IAM inbound, MCP) is made so its
name and URL are fixed; the runtime reads the vault through the vector index meanwhile. Targets are a
follow-up change with the app.

### 5. Caps: the budget only warns, and AWS has no hard cap
AWS Budgets sends mail and stops nothing, and its data lags up to a day. `bootstrap/budgets.tf` adds
`jarvis-m7-agent-3usd` (Bedrock and AgentCore; 50% actual, 80% forecast, 100% actual). It cannot tell M7 from
the rest: the M6 prompt router's Bedrock calls are in the same service line, so it can fire without M7.
**$3 is an expected-spend ceiling, not one AWS enforces.** From the server the identity can start runtimes and
call the models with no AWS-side limit (each session is bounded to 10 minutes, concurrency is not): an honest
app keeps to the caps below, and for a compromised server only the IP pin and the session limits bound the
damage. An AWS Budgets action that attaches a deny policy at $3 would be a backstop; it is a human bootstrap
change and is not in this PR. The caps that bind are in code or Terraform:
1. Runtime sessions: idle timeout 60 s and max lifetime 600 s (set here; the defaults are 900 s and 8 h).
2. Per run (app): max model turns, `maxTokens` on every call, an 8-minute wall-clock kill.
3. Runs (app): 3 a day, 40 a month, counted in a ledger that survives restarts.
4. Dollars (app): token usage priced with a table in code (+25%), new work refused at $2 a month.
5. Embeddings (app): changed notes only, one rebuild a day, 50 queries a day.
6. IAM (here): full ARNs, one runtime, one index, two model families. `policy/bedrock_scope.rego` refuses wildcards,
   but it skips any policy document that is unknown at plan time. The model and index permissions are in documents
   that are known, so they are checked. **The gate does not read two policies**: the runtime's gateway statement
   (`agentcore-gateway`, one `InvokeGateway` on the gateway ARN) and, once the runtime exists, the agent's
   `agent-runtime-invoke` (the runtime's two ARNs). Those two are reviewed by hand.
`AGENT_BRIDGE` ships `0`.

### 6. Accepted risk: the runtime can read the index and has public egress
The researcher reads web pages and its role may query the vector index; the runtime has public network access
and no egress control. A page that prompt-injects the agent could make it send index excerpts to an outside
URL. What bounds it: the index holds only what the app's exclude list lets in (a hard rule in the app, applied
before indexing), `excerpt` is short, the runtime role has no Put, Delete or List on the index, and the index is a
cache of the vault, not the vault. A VPC with egress rules is the fix if this stops being acceptable.

### 7. Cost (USD a month, eu-central-1, 30 runs of 5 minutes, about 2,500 vectors, a weekly rebuild)
About **$0.7 expected, about $1.4 in a bad month**, against D7's $3:
| Line | Expected | Bad month |
| - | - | - |
| AgentCore Runtime (1 vCPU, 2 GB, arm) | 0.40 | 0.68 |
| Gateway | 0.01 | 0.03 |
| Observability (CloudWatch) | 0.05 | 0.10 |
| Nova Lite tokens | 0.07 | 0.39 |
| Titan V2 embeddings | 0.09 | 0.17 |
| S3 Vectors | 0.02 | 0.03 |
| Code zip storage | 0.05 | 0.05 |
| Roles Anywhere, SSM | 0 | 0 |
Not confirmed from AWS's own pages: the Nova Lite and Titan V2 rates and the S3 Vectors rate for
Frankfurt (third-party and US figures, Frankfurt may be about 10% higher). The first run measures
tokens and CPU and replaces these guesses. Memory and Observability beyond the defaults wait until
the first run works.

### 8. Not in this change
Any `terraform apply`; the `agentbridge` service (jarvis-brain); the agent's code.
