# bootstrap

These resources are created once. Every other stack depends on them:
- an S3 bucket that holds Terraform state (versioned, encrypted, private, TLS-only, with native locking)
- the GitHub OIDC provider and two CI roles:
  - `jarvis-infra-ci-plan`: read-only, used for plans on PRs
  - `jarvis-infra-ci-apply`: only for jobs in the `prod` environment, which needs a manual approval
- three monthly cost budgets ($3, $6, $10) that email at 80% of the forecast and at 100% of actual spend
- a fourth budget for the M7 services only (Bedrock and AgentCore, $3): it emails at 50% and 100% of actual spend and 80% of the forecast. Like the others it only warns; it stops nothing (docs/adr/0007).
- a multi-region CloudTrail trail (log file validation on) into its own private bucket, kept one year. It lives here so CI can't change or silence it.

## Chicken and egg
The state bucket can't hold its own state until it exists. So the first apply uses local state, and then the state moves into the bucket.

```bash
aws sso login --profile jarvis-admin
cp terraform.tfvars.example terraform.tfvars        # set budget_email
mv backend.tf backend.tf.off                        # first run: local state
terraform init && terraform plan                    # read the plan before applying
terraform apply
mv backend.tf.off backend.tf
cp backend.hcl.example backend.hcl                  # set the bucket from the output
terraform init -backend-config=backend.hcl -migrate-state
rm terraform.tfstate terraform.tfstate.backup       # the state now lives in S3
```

## Why
- **OIDC instead of access keys:** GitHub gets credentials that last one hour and are scoped to this repo. No key is ever stored, so there's nothing to leak or rotate.
- **Two roles:** a PR from a branch can run `plan` but never `apply`. Applying needs the `prod` environment, and that needs a human to approve.
- **`use_lockfile`:** since Terraform 1.10, S3 can lock state itself, so there's no DynamoDB lock table to pay for or manage.
- **`prevent_destroy` on the bucket:** losing the state means Terraform no longer knows what it manages.
