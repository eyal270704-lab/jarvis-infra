# Changing a role's trust policy (Eyal-run, before the merge)

The CI apply role (`ci-apply`) is denied `iam:UpdateAssumeRolePolicy` on purpose
(`bootstrap/github_oidc.tf`, `DenyNewTrustAndLongLivedCreds`). Do not weaken that deny.
So a PR that changes a role's `assume_role_policy` cannot be applied by CI: the
trust change is applied by hand, with an admin session, before the merge.

CI guards this: the plan job warns `TRUST CHANGE PENDING: Eyal-run admin apply first`,
and the apply job fails before applying anything if the trust change is still pending.

## Order

1. Eyal: admin trust apply (below), from the PR branch.
2. Merge the PR.
3. CI prod apply (Eyal approves the `prod` environment on GitHub). Its plan must show no `assume_role_policy` change.

## Steps (PR #24: the four roles)

```sh
aws sso login --profile <admin-profile>        # admin SSO, MFA prompt
export AWS_PROFILE=<admin-profile>
git fetch origin && git switch m9-9-4-narrow-trust   # this branch, not main

terraform -chdir=envs/prod init -input=false \
  -backend-config="bucket=<TF_STATE_BUCKET>" -backend-config="key=prod/terraform.tfstate" \
  -backend-config="region=eu-central-1" -backend-config="use_lockfile=true" -backend-config="encrypt=true"
```

Use one targeted list for plan and apply, exactly these four `aws_iam_role` resources
(add the same `TF_VAR_*` values CI uses if the plan asks for them):

```sh
T='-target=module.identity.aws_iam_role.this
   -target=module.pc_identity.aws_iam_role.pc
   -target=module.pc_identity.aws_iam_role.bridge
   -target=module.agent_identity.aws_iam_role.agent'

terraform -chdir=envs/prod plan  -out=trust.tfplan $T   # read it: 4 roles, assume_role_policy only
terraform -chdir=envs/prod apply trust.tfplan
```

Keep the server reachable on another path (tunnel or SSH) while you do this.

## Verify

```sh
terraform -chdir=envs/prod plan -out=after.tfplan
terraform -chdir=envs/prod show -json after.tfplan | jq -r '
  .resource_changes[] | select(.type=="aws_iam_role" and (.change.actions|index("update")))
  | select(.change.before.assume_role_policy != .change.after.assume_role_policy) | .address'
```

Empty output means no `assume_role_policy` change is left, and the CI apply can run.
Other changes in that plan (the four Roles Anywhere profiles) are applied by CI.
