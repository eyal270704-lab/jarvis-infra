# GitHub Actions gets short-lived AWS credentials through OIDC: no access keys
# stored in GitHub. Two roles, split by trust:
#   plan  - PRs and main of this repo only; read-only, may read state and write lock files
#   apply - only jobs running in the "prod" GitHub environment (owner approval, main only)

locals {
  account_id = data.aws_caller_identity.current.account_id
  ci_roles   = "arn:aws:iam::${local.account_id}:role/jarvis-infra-ci-*"
  ci_pols    = "arn:aws:iam::${local.account_id}:policy/jarvis-infra-ci-*"
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # No thumbprint: AWS validates GitHub's OIDC certificate against its own trusted CAs.
}

data "aws_iam_policy_document" "plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Not "<prefix>:*": that would admit any branch push and any environment.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values = [
        "${var.github_sub_prefix}:pull_request",
        "${var.github_sub_prefix}:ref:refs/heads/main",
      ]
    }
  }
}

data "aws_iam_policy_document" "apply_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_sub_prefix}:environment:prod"]
    }
  }
}

# ---------------------------------------------------------------- plan role

# Plan reads state and takes the lock; it can never rewrite or delete state.
# Bootstrap's state is off limits: CI never plans bootstrap, and that state is
# the human-only side (budget email, the app parameters' metadata).
data "aws_iam_policy_document" "plan_state" {
  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn]
  }
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*"]
  }
  statement {
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*.tflock"]
  }
  statement {
    sid       = "DenyBootstrapState"
    effect    = "Deny"
    actions   = ["s3:GetObject*", "s3:PutObject*", "s3:DeleteObject*"]
    resources = ["${aws_s3_bucket.tfstate.arn}/bootstrap/*"]
  }
}

# ReadOnlyAccess can read secrets (SSM SecureString through the aws/ssm key,
# Lambda env vars, Secrets Manager). Plan logs are public on this repo.
# Consequence (M2, docs/adr/0003): no CI-planned stack manages aws_ssm_parameter,
# whose refresh always reads WithDecryption. The parameters live here, in
# bootstrap; envs/prod only writes values (put-parameter at apply time).
data "aws_iam_policy_document" "plan_no_secrets" {
  statement {
    sid    = "DenySecretReads"
    effect = "Deny"
    actions = [
      "ssm:GetParameter*",
      "secretsmanager:GetSecretValue",
      "kms:Decrypt",
      "ecs:DescribeTaskDefinition",
    ]
    resources = ["*"]
  }

  # Lambda env vars can hold secrets, so the plan role still can't read them,
  # except the M8 watchdog functions: their env holds only SSM parameter names
  # (secrets are read from /jarvis/watchdog at run time), and the provider
  # can't refresh a managed function without GetFunction (every PR plan failed).
  statement {
    sid    = "DenyLambdaReadsExceptWatchdog"
    effect = "Deny"
    actions = [
      "lambda:GetFunction",
      "lambda:GetFunctionConfiguration",
    ]
    not_resources = ["arn:aws:lambda:*:*:function:jarvis-watchdog-*"]
  }
}

resource "aws_iam_role" "ci_plan" {
  name                 = "jarvis-infra-ci-plan"
  assume_role_policy   = data.aws_iam_policy_document.plan_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "ci_plan_readonly" {
  role       = aws_iam_role.ci_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

resource "aws_iam_role_policy" "ci_plan_state" {
  name   = "tfstate-read-and-lock"
  role   = aws_iam_role.ci_plan.id
  policy = data.aws_iam_policy_document.plan_state.json
}

resource "aws_iam_role_policy" "ci_plan_no_secrets" {
  name   = "deny-secret-reads"
  role   = aws_iam_role.ci_plan.id
  policy = data.aws_iam_policy_document.plan_no_secrets.json
}

# --------------------------------------------------------------- apply role

# Admin, but only reachable from the approved "prod" environment, and fenced
# by explicit Deny statements (an explicit Deny beats any Allow).
# TODO(M2): replace AdministratorAccess with a scoped policy.
resource "aws_iam_role" "ci_apply" {
  name                 = "jarvis-infra-ci-apply"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "ci_apply_admin" {
  role       = aws_iam_role.ci_apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# Every role CI creates must carry this boundary: whatever policy gets attached,
# the role can never write IAM or reach the CI roles.
data "aws_iam_policy_document" "workload_boundary" {
  statement {
    sid       = "AllowWorkloads"
    actions   = ["*"]
    resources = ["*"]
  }
  statement {
    sid    = "DenyIamWrites"
    effect = "Deny"
    actions = [
      "iam:Create*", "iam:Delete*", "iam:Put*", "iam:Attach*", "iam:Detach*",
      "iam:Update*", "iam:Add*", "iam:Remove*", "iam:Set*", "iam:Tag*", "iam:Untag*",
      "iam:PassRole",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "DenyCiRoles"
    effect    = "Deny"
    actions   = ["sts:AssumeRole*", "sts:TagSession"]
    resources = [local.ci_roles]
  }
}

resource "aws_iam_policy" "workload_boundary" {
  name        = "jarvis-infra-ci-workload-boundary"
  description = "Permissions boundary required on every role that CI creates."
  policy      = data.aws_iam_policy_document.workload_boundary.json
}

data "aws_iam_policy_document" "ci_apply_guardrails" {
  # The CI roles, their policies (incl. the boundary) and the OIDC provider
  # are untouchable from CI. Only a human (SSO + MFA) changes them, via bootstrap.
  statement {
    sid       = "DenySelfEscalation"
    effect    = "Deny"
    actions   = ["iam:*"]
    resources = [aws_iam_openid_connect_provider.github.arn, local.ci_roles, local.ci_pols]
  }

  # New roles only with the workload boundary; the boundary can't be swapped or removed.
  statement {
    sid       = "RequireBoundary"
    effect    = "Deny"
    actions   = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"]
    resources = ["*"]
    condition {
      test     = "StringNotEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.workload_boundary.arn]
    }
  }

  # No new trust paths and no long-lived credentials from CI.
  statement {
    sid    = "DenyNewTrustAndLongLivedCreds"
    effect = "Deny"
    actions = [
      "iam:DeleteRolePermissionsBoundary",
      "iam:CreateOpenIDConnectProvider",
      "iam:UpdateOpenIDConnectProviderThumbprint",
      "iam:AddClientIDToOpenIDConnectProvider",
      "iam:CreateSAMLProvider",
      "iam:UpdateSAMLProvider",
      "iam:UpdateAssumeRolePolicy",
      "iam:CreateUser",
      "iam:CreateAccessKey",
      "iam:CreateLoginProfile",
      "iam:UpdateLoginProfile",
      "iam:CreateServiceSpecificCredential",
      "sso:*",
      "sso-directory:*",
      "identitystore:*",
    ]
    resources = ["*"]
  }

  # Organization and account writes only (reads stay allowed for data sources).
  statement {
    sid    = "DenyOrgAndAccountWrites"
    effect = "Deny"
    actions = [
      "organizations:Create*", "organizations:Delete*", "organizations:Leave*",
      "organizations:Remove*", "organizations:Invite*", "organizations:Accept*",
      "organizations:Attach*", "organizations:Detach*", "organizations:Update*",
      "organizations:Move*", "organizations:Enable*", "organizations:Disable*",
      "organizations:Register*", "organizations:Deregister*", "organizations:Put*",
      "account:Put*", "account:Delete*", "account:Enable*", "account:Disable*",
      "account:Close*", "account:Accept*", "account:Start*",
    ]
    resources = ["*"]
  }

  # The state bucket's settings stay as bootstrap made them; history can't be purged;
  # bootstrap's own state is off limits.
  statement {
    sid    = "ProtectStateBucket"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket*",
      "s3:PutBucket*",
      "s3:PutReplicationConfiguration",
      "s3:PutLifecycleConfiguration",
      "s3:PutEncryptionConfiguration",
    ]
    resources = [aws_s3_bucket.tfstate.arn]
  }
  statement {
    sid       = "ProtectStateHistory"
    effect    = "Deny"
    actions   = ["s3:DeleteObjectVersion"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*"]
  }
  statement {
    sid       = "ProtectBootstrapState"
    effect    = "Deny"
    actions   = ["s3:GetObject*", "s3:PutObject*", "s3:DeleteObject*"]
    resources = ["${aws_s3_bucket.tfstate.arn}/bootstrap/*"]
  }

  # The audit log bucket: CloudTrail writes, CI only reads.
  statement {
    sid    = "ProtectAuditLogs"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket*",
      "s3:PutBucket*",
      "s3:PutLifecycleConfiguration",
      "s3:PutEncryptionConfiguration",
      "s3:PutReplicationConfiguration",
      "s3:PutObject*",
      "s3:DeleteObject*",
    ]
    resources = [aws_s3_bucket.cloudtrail.arn, "${aws_s3_bucket.cloudtrail.arn}/*"]
  }

  # Budgets are the cost alarm; CloudTrail is the audit trail. CI can't silence either.
  statement {
    sid    = "ProtectAlarmsAndAudit"
    effect = "Deny"
    actions = [
      "budgets:ModifyBudget",
      "budgets:DeleteBudgetAction",
      "budgets:UpdateBudgetAction",
      "cloudtrail:StopLogging",
      "cloudtrail:DeleteTrail",
      "cloudtrail:UpdateTrail",
      "cloudtrail:PutEventSelectors",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "ci_apply_guardrails" {
  name   = "guardrails-deny"
  role   = aws_iam_role.ci_apply.id
  policy = data.aws_iam_policy_document.ci_apply_guardrails.json
}
