# Education pilot: from zero to first login, and afterwards

The stack is `envs/edu`; why it looks like this is in [ADR 0009](../adr/0009-edu-pilot-on-google-cloud.md).
Everything here is run by the owner, with their own Google login. CI never applies it.

**Before you start**, have these answers, because they can change the setup: the Ministry's on where data may be and
whether it wants a customer-managed encryption key (that can only be chosen when the database is created), and the
school's signed data processing agreement. Steps 1 to 8 hold no student data, so they can be done and torn down as a trial.

You need: `gcloud`, `terraform` 1.11 or later, `gh`, `openssl`, and the AWS SSO login that reads this repo's state.
Commands are for bash (Git Bash on Windows is fine). Use one terminal throughout; it keeps these:

```sh
export P=<new-project-id>        # globally unique, can't be changed later
export R=me-west1
gcloud config set project "$P"   # after step 1 has created it
```

The logs of this stack are in their own bucket in Israel, so plain `gcloud logging read` finds nothing. Use:

```sh
edulogs() { gcloud logging read "$1" --bucket=edu --location="$R" --view=_AllLogs --freshness="${2:-1h}" --limit=50; }
```

## First time

### 1. Google Cloud project and billing (15 minutes)
1. In the [console](https://console.cloud.google.com/billing), make a billing account. A free-trial account has to be upgraded
   to a paid one before the class starts: when a trial ends, its resources stop.
2. The [Cloud Data Processing Addendum](https://cloud.google.com/terms/data-processing-addendum) is part of the agreement you accept there. Save a copy,
   with the date, for the school's file.
3. ```sh
   gcloud auth login
   gcloud projects create "$P" --name="Education pilot"
   gcloud billing accounts list
   gcloud billing projects link "$P" --billing-account=<billing-account-id>
   gcloud config set project "$P"
   gcloud services enable cloudresourcemanager.googleapis.com serviceusage.googleapis.com
   gcloud auth application-default login
   gcloud auth application-default set-quota-project "$P"
   ```

**Check:** `gcloud billing projects describe "$P" --format='value(billingEnabled)'` says `True`.

### 2. Fill in the variables
```sh
cd envs/edu
cp terraform.tfvars.example terraform.tfvars
cp backend.hcl.example backend.hcl               # the account id in the bucket name, as in envs/prod
gcloud projects describe "$P" --format='value(projectNumber)'      # project_number
gh api repos/eyal270704-lab/edu-agent --jq .id                     # github_repository_id
aws sso login --profile jarvis-admin
terraform init -backend-config=backend.hcl
```
Both files are git-ignored. Leave `image` out for now.

**Check:** `git status` shows nothing new, and `terraform init` ends with "successfully initialized".

### 3. First apply: everything that doesn't need the app (20 minutes, the database is slow)
```sh
terraform plan -out=tfplan
terraform apply tfplan
```
**The plan must say 40 to add, 0 to change, 0 to destroy.** If the apply stops with "API has not been used" or "is disabled",
the API was switched on seconds ago: wait two minutes, then plan and apply again. From here on it costs about $1 a day.

**Check:**
```sh
gcloud sql instances describe edu-db --format='value(state, region, settings.backupConfiguration.location, ipAddresses[].type)'
```
says `RUNNABLE`, `me-west1`, `me-west1`, `PRIVATE`. A `PRIMARY` in that line would be a public address: stop.

### 4. Database user and the three secrets
Nothing below prints a secret.
```sh
PW="$(openssl rand -hex 24)"
gcloud sql users create edu --instance=edu-db --password="$PW"
printf 'postgresql://edu:%s@%s:5432/edu?sslmode=require' "$PW" "$(terraform output -raw database_private_ip)" |
  gcloud secrets versions add edu-database-url --data-file=-
unset PW
openssl rand -hex 32 | tr -d '\n' | gcloud secrets versions add edu-secret-key --data-file=-
openssl rand -base64 32 | tr '+/' '-_' | tr -d '\n' | gcloud secrets versions add edu-data-key --data-file=-
```
**Now copy the data key into your password manager:** `gcloud secrets versions access latest --secret=edu-data-key`. It encrypts every student's
name. If it is lost the names are gone, and no backup helps.

**Check:** `for s in edu-database-url edu-secret-key edu-data-key; do gcloud secrets versions list "$s" --format='value(name, state)'; done`
shows one `enabled` version each.

### 5. Let the app's repository deploy
1. In `edu-agent`, **protect `main`** (pull request, one approval, no force push): whoever can put code there can read student
   data. GitHub offers this for a private repository only on a paid plan; without one, keep the list of people with write access to yourself.
2. Repository variables (none is secret):
   ```sh
   G=eyal270704-lab/edu-agent
   gh variable set EDU_PROJECT -R $G --body "$P"
   gh variable set EDU_REGISTRY -R $G --body "$(terraform output -raw image_repository)"
   gh variable set EDU_DEPLOY_SA -R $G --body "$(terraform output -raw deploy_service_account)"
   gh variable set EDU_WIF_PROVIDER -R $G --body "$(terraform output -raw workload_identity_provider)"
   gh variable set EDU_BASE_URL -R $G --body "$(terraform output -raw base_url)"
   ```
3. Add the workflow at the end of this page as `.github/workflows/deploy.yml` in `edu-agent`, and merge it.
4. Build the first image without rolling it out: `gh workflow run deploy.yml -R $G -f roll_out=false`

**Check:** the run is green and its summary shows `...@sha256:...`. The same line is in
`gcloud artifacts docker images list "$(terraform output -raw image_repository)"`.

### 6. Second apply: the app
Put that full `...@sha256:...` line in `terraform.tfvars` as `image`, then plan and apply as in step 3.
**The plan must say 18 to add, 0 to change, 0 to destroy.** The apply runs the database migration first, then starts the app.

If it stops at the migrate job or the service, read why with `edulogs 'severity>=ERROR OR resource.type="cloud_run_job"'`, fix it and
apply again. "Cannot start" lists every setting that is wrong; a password error means step 4 again.

**Check:**
```sh
curl -fsS "$(terraform output -raw base_url)/api/health"
```
says `"status":"ok"` and `"db":"postgresql"`. The first call can take a minute.

### 7. First login
```sh
gcloud run jobs execute edu-admin --region="$R" --args=create-staff,--help --wait
edulogs 'resource.type="cloud_run_job" AND resource.labels.job_name="edu-admin"'
```
shows how the app's `create-staff` wants the name, email and role (it was being written when this page was). Run it the same way for
yourself as admin. **Never put a password in `--args`:** arguments are kept in the job's history and in Google's audit log.

**Check:** open `terraform output -raw base_url` on a phone, sign in, and see an empty site without the "דמו" banner.

### 8. Prove the alarms and the sign-in limit, before anyone depends on them
1. **Mail:** console, Monitoring, Alerting, Notification channels, "Education app alerts", **Send test notification**. It arrives.
2. **A failing job alerts:** `gcloud run jobs execute edu-admin --region="$R" --args=no-such-command --wait` fails, and within
   about ten minutes a mail says "edu: a job failed".
3. **Scheduled jobs run:** `gcloud scheduler jobs run edu-purge --location="$R"`, then
   `gcloud run jobs executions list --job=edu-purge --region="$R"` shows one completed. With no class it deletes nothing.
4. **The sign-in limit sees real addresses.** From one phone on mobile data, type 100 wrong student codes (or loop `curl` from a
   laptop) until it says "too many". A phone on another network must still be able to sign in. If it can't, the app
   sees one address for everybody, and one prankster could lock out the class: fix `FORWARDED_ALLOW_IPS` in
   `modules/gcp_edu_app/main.tf` before going on.
5. Do one [restore drill](#restore-drill).

### 9. The class
In the app: create the class, sign the readiness gates, record each parent's consent, print the cards. Students can't get in before
that; the app enforces it. In lesson weeks, `min_instances = 1` avoids the cold start (about $13 a month).

## Afterwards

### Deploy
Outside lessons: `gh workflow run deploy.yml -R eyal270704-lab/edu-agent`. It builds, migrates, moves the jobs, then the site. A version
that doesn't answer its health check gets no visitors, and the old one goes on.

Why outside lessons: from the migration until the new version is up, no new instance of the old version can start.

**Check:** the health check above shows the new `version`.

### Rollback
Only if the bad version brought **no migration**:
```sh
gcloud run revisions list --service=edu --region="$R" --limit=5
gcloud run services update-traffic edu --region="$R" --to-revisions=<previous-revision>=100
```
After a migration the old version refuses to start (its database version doesn't match). Then fix forward, or restore the
database to before the deploy as well.

**Check:** the health check shows the old `version`. The next deploy sends visitors to the newest version again by itself.

### Restart (after changing a secret)
```sh
gcloud run services update edu --region="$R" --update-labels=restarted="$(date +%s)"
```
Jobs read secrets at every run and need nothing.

### Restore
Outside lessons, and tell the teacher. First write down which students were deleted since the point you go back to: they come back with it.

**Last night's backup, same database.** Loses the day; nothing else changes.
```sh
gcloud sql backups list --instance=edu-db
gcloud sql backups restore <backup-id> --restore-instance=edu-db
```
If the database password changed since that backup, set it again (next section).

**An exact minute, up to 7 days back.** Google always restores this to a new instance.
```sh
gcloud sql instances clone edu-db edu-db-2 --point-in-time=2027-01-31T09:55:00Z     # UTC
IP="$(gcloud sql instances describe edu-db-2 --format='value(ipAddresses[0].ipAddress)')"
gcloud secrets versions access latest --secret=edu-database-url | sed -E "s/@[0-9.]+:/@$IP:/" |
  gcloud secrets versions add edu-database-url --data-file=-
```
Restart the app and check it. Then tell Terraform: set `database_instance = "edu-db-2"` in `terraform.tfvars`, and
```sh
terraform state rm module.app.google_sql_database.edu module.app.google_sql_database_instance.this
terraform import module.app.google_sql_database_instance.this "projects/$P/instances/edu-db-2"
terraform import module.app.google_sql_database.edu "projects/$P/instances/edu-db-2/databases/edu"
terraform plan       # must not destroy or replace anything
```
Delete the old instance once you are sure, as in the drill's clean-up.

**After either one:** delete those students again in the app, and run `gcloud run jobs execute edu-purge --region="$R" --wait`.

**Check:** a student's page shows work from just before the chosen time, and the deleted students are gone.

### Restore drill
Before the first class and once during the pilot. It copies the database, counts what is in the copy, and deletes the copy (about 30 minutes, cents).
```sh
SA="edu-app@$P.iam.gserviceaccount.com"
IMAGE="$(gcloud run jobs describe edu-admin --region="$R" --format='value(spec.template.spec.template.spec.containers[0].image)')"

gcloud sql instances clone edu-db edu-db-drill --point-in-time="$(date -u -d '-15 minutes' +%Y-%m-%dT%H:%M:%SZ)"
IP="$(gcloud sql instances describe edu-db-drill --format='value(ipAddresses[0].ipAddress)')"
gcloud secrets versions access latest --secret=edu-database-url | sed -E "s/@[0-9.]+:/@$IP:/" |
  gcloud secrets create edu-drill-url --replication-policy=user-managed --locations="$R" --data-file=-
gcloud secrets add-iam-policy-binding edu-drill-url --member="serviceAccount:$SA" --role=roles/secretmanager.secretAccessor

gcloud run jobs deploy edu-drill --region="$R" --image="$IMAGE" --service-account="$SA" --max-retries=1 \
  --network=edu --subnet=edu-run --vpc-egress=all-traffic --set-secrets=EDU_DATABASE_URL=edu-drill-url:latest \
  --command=python --execute-now --wait \
  --args='^|^-c|import os, psycopg; print(psycopg.connect(os.environ["EDU_DATABASE_URL"]).execute("select (select count(*) from students), (select max(at) from audit_log)").fetchone())'
edulogs 'resource.labels.job_name="edu-drill"'
```
**Check:** the log line shows the number of students the class has, and an audit time from before the copy. Write the date and how long it took in the school's file.

Clean up, every time: it is a second copy of student data.
```sh
gcloud run jobs delete edu-drill --region="$R"
gcloud secrets delete edu-drill-url
gcloud sql instances patch edu-db-drill --no-deletion-protection --no-final-backup
gcloud sql instances delete edu-db-drill
gcloud sql instances list       # edu-db only
```

### Key rotation
Each of these: outside lessons, then restart, then the health check. Afterwards disable the old version with
`gcloud secrets versions disable <n> --secret=<name>`, and destroy it a week later.

- **Database password** (when someone who knew it leaves). About a minute of errors.
  ```sh
  PW="$(openssl rand -hex 24)"
  gcloud secrets versions access latest --secret=edu-database-url | sed -E "s/:[0-9a-f]{48}@/:$PW@/" |
    gcloud secrets versions add edu-database-url --data-file=-
  gcloud sql users set-password edu --instance=edu-db --password="$PW"
  unset PW
  ```
- **Session key** (`edu-secret-key`): add a new version as in step 4. Everybody has to sign in again.
- **Data key** (`edu-data-key`): the new key goes **in front of** the old one, separated by a comma. New text uses the first, old text still opens with the second.
  ```sh
  NEW="$(openssl rand -base64 32 | tr '+/' '-_')"
  printf '%s,%s' "$NEW" "$(gcloud secrets versions access latest --secret=edu-data-key)" |
    gcloud secrets versions add edu-data-key --data-file=-
  unset NEW
  ```
  Copy the new value to the password manager. Only drop the old key once the app has re-encrypted everything with the new one
  (see `eduagent --help` for the command) **and** 7 days have passed: older backups still need it.
- **Deploys and Google logins** have no key to rotate.

### Once a month (5 minutes)
- `terraform plan` shows no changes you can't explain.
- `gcloud run jobs executions list --job=edu-purge --region="$R" --limit=31`: one success a day. No alert fires if the schedule itself stops.
- `gcloud sql backups list --instance=edu-db`: 7 recent ones, location `me-west1`.
- The bill, against the ADR's table.

### Custom domain (optional, off)
Only with the school's agreement: Cloudflare then sees students' answers in the clear. Fill in `custom_domain` in `terraform.tfvars`, set
`CLOUDFLARE_API_TOKEN` (account: Workers Scripts edit; zone: Workers Routes and DNS edit) in the terminal, plan (2 to add, 5 to change: the service and the four jobs learn the new address) and apply.
The host name must have no DNS record yet. Then update `EDU_BASE_URL` in the app's repository.
**Check:** the health check on the new address, then a sign-in.

### Tear-down
When the pilot ends, or if step 1 to 8 were a trial.
1. Give the school what it is owed (the app's export), then delete the class's students in the app.
2. The database, without a last copy:
   ```sh
   gcloud sql instances patch edu-db --no-deletion-protection --no-final-backup
   gcloud sql instances delete edu-db
   gcloud sql backups list        # must end up empty: gcloud sql backups delete <id> for whatever is left
   ```
3. The budget, which lives on the billing account: `gcloud billing budgets list --billing-account=<id>`, then `gcloud billing budgets delete <name>`.
4. With `custom_domain` on: remove it from `terraform.tfvars` and apply first, while the rest still exists.
5. Everything else: `gcloud projects delete "$P"`. Google keeps it recoverable for 30 days, then erases it.
6. Delete `edu/terraform.tfstate` from the state bucket and the `EDU_*` variables from the app's repository.

**Check:** `gcloud projects describe "$P" --format='value(lifecycleState)'` says `DELETE_REQUESTED`. Write the date in the school's file; 30 days later the data is gone.

## The app's deploy workflow
For `edu-agent`, as `.github/workflows/deploy.yml`. By hand on purpose: a deploy has a right moment, outside lessons.

```yaml
name: deploy

on:
  workflow_dispatch:
    inputs:
      roll_out:
        description: "Put it live (false: only build and push the image)"
        type: boolean
        default: true

permissions:
  contents: read
  id-token: write # traded for an hour of the edu-deploy service account

concurrency:
  group: deploy
  cancel-in-progress: false

jobs:
  deploy:
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    env:
      REGION: me-west1
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - id: auth
        uses: google-github-actions/auth@9f7340860df7cdfaba9f643d21e26ff0024a5e77 # v3.1.0
        with:
          workload_identity_provider: ${{ vars.EDU_WIF_PROVIDER }}
          service_account: ${{ vars.EDU_DEPLOY_SA }}
          token_format: access_token
      - uses: docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550 # v4.8.0
        with:
          registry: me-west1-docker.pkg.dev
          username: oauth2accesstoken
          password: ${{ steps.auth.outputs.access_token }}
      - id: build
        uses: docker/build-push-action@c3c9e263c25d99ce0380d002d59b67737d91b0dc # v7.4.0
        with:
          context: .
          push: true
          provenance: false # one plain image, one digest
          tags: ${{ vars.EDU_REGISTRY }}/edu-agent:${{ github.sha }}
      - uses: google-github-actions/setup-gcloud@aa5489c8933f4cc7a4f7d45035b3b1440c9c10db # v3.0.1
        with:
          project_id: ${{ vars.EDU_PROJECT }}
      - name: image
        env:
          IMAGE: ${{ vars.EDU_REGISTRY }}/edu-agent@${{ steps.build.outputs.digest }}
        run: |
          echo "IMAGE=$IMAGE" >> "$GITHUB_ENV"
          echo "\`$IMAGE\`" >> "$GITHUB_STEP_SUMMARY"
      - name: migrate
        if: inputs.roll_out
        run: |
          gcloud run jobs update edu-migrate --region="$REGION" --image="$IMAGE"
          gcloud run jobs execute edu-migrate --region="$REGION" --wait
      - name: site and jobs
        if: inputs.roll_out
        run: |
          gcloud run services update edu --region="$REGION" --image="$IMAGE"
          gcloud run services update-traffic edu --region="$REGION" --to-latest
          for job in edu-weekly edu-purge edu-admin; do
            gcloud run jobs update "$job" --region="$REGION" --image="$IMAGE"
          done
      - name: check
        if: inputs.roll_out
        env:
          BASE_URL: ${{ vars.EDU_BASE_URL }}
        run: curl -fsS --retry 5 --retry-all-errors --max-time 90 "$BASE_URL/api/health"
```
