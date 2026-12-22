# ADR 0009: Education pilot on Google Cloud in Israel

- **Status:** proposed, 2026-12-22. Nothing is applied.

## Context
The education app (repo `edu-agent`: one container with FastAPI and the static site, and Postgres 16) is
ready to be tried with one real grade 9 class: about 35 students aged 14 and 15, one teacher, a counselor.
Until now it ran only as a demo with an invented class on the Jarvis server.

Real students change what the infrastructure has to promise:
- **Where the data is.** The product plan assumes it stays in Israel until the Ministry of Education says
  what it requires. A learning profile of a minor is treated as especially sensitive.
- **Who can reach it**, and being able to show that to a school.
- **That deleted means deleted**, in backups and logs too.
- **A small bill**: one class, a few hours of use a day.

## Decision
A separate stack, `envs/edu`: its own Google Cloud project, state key and identities, sharing nothing with
the Jarvis stack. Cloud Run and Cloud SQL in `me-west1` (Tel Aviv). A person applies it; CI only checks it,
and holds no Google credential.

### 1. How the app reaches the database: a private address
| Option | Verdict |
| - | - |
| **A. Private address, Cloud Run on a private network (Direct VPC egress)** | **Chosen.** The database has no internet address at all. Four free resources more, and one sentence a school understands. |
| B. Cloud SQL connector (built into Cloud Run) | Fewer parts and no start delay. But the database needs a public address (nothing may connect to it without Google credentials), and the container keeps its way out to the internet. |

A gives a second thing: all traffic leaves through that network, and it has no way out. **The containers can
reach the database and nothing else.** A bug or a bad package has nowhere to send a student's work. An
app version that needs the internet (a language model) needs a NAT in a reviewed change first.

What A costs: Google warns that a new instance may need a minute or more to connect. So the start check
waits up to three minutes, the uptime check every five minutes keeps one instance warm most of the time, and
`min_instances = 1` (about $13 a month) removes the wait in lesson weeks.

### 2. Secrets never touch Terraform
Three secrets are created empty and filled by hand: the database address with its password, the session key,
and the key that encrypts students' names. The database user is made by hand for the same reason. This is
the rule of ADR 0003. It is why there are two applies: an image and the secret values can only exist after the first.

### 3. Identities
| Identity | May |
| - | - |
| `edu-app` (service and jobs) | read those three secrets. No project role. |
| `edu-scheduler` | start the `weekly` and `purge` jobs |
| `edu-deploy` (GitHub, no key) | push images, change this service and these jobs, act as `edu-app` |

GitHub gets `edu-deploy` only from the app repository's numeric id, its `main` branch, and a push or a manual
run. **So whoever can put code on that `main` can read student data.** Protecting that branch is part of the setup
(the repository is private, where GitHub offers it only on a paid plan).

### 4. Data leaves on time
- Backups and point-in-time recovery: 7 days, both in `me-west1`. Left unset, Cloud SQL puts backups in a
  multi-region, which for Tel Aviv is outside the country.
- A deleted student is gone from the last backup after 7 days. A restore brings deleted students back, so the
  runbook ends every restore by deleting them again.
- Logs: 30 days, in a bucket in `me-west1` instead of Google's global default. No bodies: Cloud Run doesn't
  log them, the app logs routes and not ids, and Postgres is told not to quote failing rows or statements.

### 5. What is guarded by machine
`policy/gcp_edu.rego` refuses a plan with anything outside `me-west1`, a public or unprotected database, longer
backups, a secret value in state, a grant to everyone, or a wider deploy trust. CI plans the stack
without credentials (`envs/edu/tests/offline_plan.sh`) and runs those rules on it.

### 6. Left out on purpose
- **Customer-managed encryption keys (CMEK).** Google already encrypts at rest and the app encrypts names and
  sensitive text with its own key. CMEK adds a way to lose everything (destroy the key) and one more service
  identity. **It can only be chosen when a database is created**, so if the Ministry asks for it, ask before the first class.
- **High availability.** It doubles the database price; an hour of downtime in a pilot is a postponed lesson.
- **A language model.** The app runs with `EDU_LLM=none`. Google's terms forbid its generative AI in an app
  "likely to be accessed by individuals under the age of 18" ([Service Terms, Age Restrictions](https://cloud.google.com/terms/service-terms)),
  so Gemini on Vertex AI, which the product plan recommends for the student side, is not available for it.
- **Location rule in the organisation policy.** It needs a Google Cloud organisation, which a private account
  doesn't have. If the project ever sits under one: set `gcp.resourceLocations` to `in:me-west1-locations`
  ([value groups](https://docs.cloud.google.com/resource-manager/docs/organization-policy/defining-locations)), and
  enforce `sql.restrictPublicIp` and `iam.disableServiceAccountKeyCreation`. It doesn't affect resources that
  exist already. Until then `policy/gcp_edu.rego` does the job for everything made through Terraform.

## Alternatives
| | Where the data is | A month | Verdict |
| - | - | - | - |
| **Google Cloud, me-west1** | Israel | about $32 | **Chosen.** Costs nothing while nobody is using it, apart from the database. |
| The Jarvis server (Hetzner, Falkenstein) | Germany | $0 more | Fine for the demo. Children's records next to a personal assistant that runs shell commands, on one disk, outside Israel: no. |
| AWS `il-central-1` (Tel Aviv) | Israel | about $65 | Equally good on location, and this repo knows AWS. App Runner isn't offered there, so it means Fargate, a load balancer and three public addresses that bill around the clock. The one to take if the Ministry or the school asks for AWS. |

## Cost of one class
US dollars a month, before VAT, list prices read on 2026-12-22 for `me-west1`.

| Line | Quantity assumed | Price | A month |
| - | - | - | - |
| Cloud SQL `db-g1-small` | always on | $28.105 a month | 28.11 |
| Its disk | 10 GiB SSD | $0.187 per GiB | 1.87 |
| Backups and recovery logs | 3 GiB | $0.088 per GiB | 0.26 |
| Cloud Run, CPU | 60 hours with a request open, 1 vCPU | 180,000 vCPU-seconds free, then $0.000024 | 0.86 |
| Cloud Run, memory and requests | 1 GiB for the same hours, under 2 million requests | inside the free tier | 0 |
| Jobs | about 35 one-minute runs | $0.000018 per vCPU-second | 0.04 |
| Traffic out | 5 GiB | $0.15 per GiB | 0.75 |
| Images | 2 GiB | 0.5 GiB free, then about $0.10 per GiB | 0.15 |
| Secrets, scheduler, logs, uptime check | 3 versions, 2 jobs, under 50 GiB, about 50,000 checks | inside the free tiers | 0 |
| Alerts | 3 metrics | free until 2027-09-01, then $0.35 each | 0 |
| **Total** | | | **about 32** |

- **It hardly depends on the class**: 94% is the database, which runs day and night. A second class adds cents.
- **Upgrades:** no cold starts, +$13. A dedicated database CPU with an SLA (`db-custom-1-3840`), +$26. Google
  doesn't cover shared-CPU databases with its SLA.
- **Worst case, both app instances busy all month:** about $135 more. The budget mails at 50% and 100%; it stops nothing.
- Google offers [new customers $300 of credit](https://cloud.google.com/about/locations/), which would cover the first months.
- Free tiers are per billing account: another project on the same account shares them.

Sources: [Cloud SQL](https://cloud.google.com/sql/pricing), [Cloud Run](https://cloud.google.com/run/pricing),
[network](https://cloud.google.com/vpc/network-pricing), [Artifact Registry](https://cloud.google.com/artifact-registry/pricing),
[Secret Manager](https://cloud.google.com/secret-manager/pricing), [Cloud Scheduler](https://cloud.google.com/scheduler/pricing),
[Logging and Monitoring](https://cloud.google.com/products/observability/pricing). AWS, from its public price list for
`il-central-1`: [RDS](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonRDS/current/il-central-1/index.csv)
(db.t4g.micro $0.018 an hour, 20 GB at $0.153), [Fargate](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonECS/current/il-central-1/index.csv)
(Arm, 0.5 vCPU and 1 GB, $0.0253 an hour), [load balancer](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSELB/current/il-central-1/index.csv)
($0.02646 an hour), [public IPv4](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonVPC/current/il-central-1/index.csv) ($0.005 an hour each).

## Consequences
- A second cloud to know, with its own login. The state stays in the existing S3 bucket (Frankfurt) under `edu/`:
  it holds resource names, the alert address and the billing account id, and nothing about students.
- **What Google commits to.** For services on its [data residency list](https://cloud.google.com/terms/data-residency), Google stores
  customer data at rest only in the chosen region. Cloud Run, Cloud SQL, Secret Manager, Artifact Registry and Cloud Logging are on the
  list. Cloud Scheduler isn't, and Cloud Monitoring only in part: they hold job names, addresses and counts, no student data.
- Outside Israel by design: Google's admin audit log, which names operators, and the optional custom domain. With
  that domain on, **Cloudflare sees students' answers in the clear**; it is off by default.
- The app refuses to start on a database whose version isn't its own. So a deploy that migrates cuts off the old
  version's new instances, and rolling back past a migration means a restore. Deploy outside lessons.
- An apply is manual, so drift shows only when someone plans.

## Accepted risks
- One identity, `edu-app`, also owns the database schema. A second database user without ownership would limit a break-in
  through the app; worth doing once there is more than one class.
- The database connection is encrypted, but the server's certificate isn't checked against an authority. It never leaves a
  private network with one database on it.
- Shared-CPU database, one zone, no SLA.

## What a person has to settle first
1. **A Google Cloud project and a billing account.** Google's
   [Cloud Data Processing Addendum](https://cloud.google.com/terms/data-processing-addendum) is part of that agreement; the school will want to read it.
2. **The Ministry's answer**: must the data be in Israel, is a commercial cloud region there enough, and does it require a
   customer-managed key, a security standard or an approved-supplier listing.
3. **A data processing agreement with the school**, naming Google as sub-processor (and Cloudflare, if the custom domain is used).
4. The privacy impact assessment and parents' consent. The app holds students out until those gates are signed.
