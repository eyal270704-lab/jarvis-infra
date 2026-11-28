# GitHub Actions gets short-lived AWS credentials through OIDC: no access keys
# stored in GitHub. Two roles, split by trust:
#   plan  - any PR or branch of this repo; read-only + state access
#   apply - only jobs running in the "prod" GitHub environment (manual approval)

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
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo}:*"]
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
      values   = ["repo:${var.github_repo}:environment:prod"]
    }
  }
}

# Plan role: read everything + read/write state objects (plan refreshes and locks).
data "aws_iam_policy_document" "state_access" {
  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn]
  }
  statement {
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.tfstate.arn}/*"]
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
  name   = "tfstate-access"
  role   = aws_iam_role.ci_plan.id
  policy = data.aws_iam_policy_document.state_access.json
}

# Apply role: admin, but only reachable from the approved "prod" environment.
# Admin alone would let a merged change escalate (rewrite the CI trust to admit
# another repo, mint long-lived keys, drop the guardrails). The explicit deny
# below blocks that, and an explicit Deny beats any Allow in IAM evaluation.
# TODO(M2): replace AdministratorAccess with a scoped policy, and allow
# iam:CreateRole only with a required permissions boundary.
resource "aws_iam_role" "ci_apply" {
  name                 = "jarvis-infra-ci-apply"
  assume_role_policy   = data.aws_iam_policy_document.apply_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "ci_apply_admin" {
  role       = aws_iam_role.ci_apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

data "aws_iam_policy_document" "ci_apply_guardrails" {
  # The CI roles, the OIDC provider and this guardrail itself are untouchable
  # from CI. Only a human (Identity Center + MFA) changes them, via bootstrap.
  statement {
    sid     = "DenySelfEscalation"
    effect  = "Deny"
    actions = ["iam:*"]
    resources = [
      aws_iam_openid_connect_provider.github.arn,
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/jarvis-infra-ci-*",
    ]
  }

  # No new trust paths and no long-lived credentials from CI.
  statement {
    sid    = "DenyNewTrustAndLongLivedCreds"
    effect = "Deny"
    actions = [
      "iam:CreateOpenIDConnectProvider",
      "iam:UpdateOpenIDConnectProviderThumbprint",
      "iam:AddClientIDToOpenIDConnectProvider",
      "iam:CreateSAMLProvider",
      "iam:UpdateSAMLProvider",
      "iam:CreateRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:CreateUser",
      "iam:CreateAccessKey",
      "iam:CreateLoginProfile",
      "iam:UpdateLoginProfile",
      "sso:*",
      "sso-directory:*",
      "identitystore:*",
      "organizations:*",
      "account:*",
    ]
    resources = ["*"]
  }

  # The state bucket and its protections stay as bootstrap made them.
  statement {
    sid    = "ProtectStateBucket"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket",
      "s3:PutBucketPolicy",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketVersioning",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutLifecycleConfiguration",
      "s3:PutEncryptionConfiguration",
    ]
    resources = [aws_s3_bucket.tfstate.arn]
  }

  # Budgets are the cost alarm; CI must not be able to silence them.
  statement {
    sid       = "ProtectBudgets"
    effect    = "Deny"
    actions   = ["budgets:ModifyBudget", "budgets:DeleteBudgetAction", "budgets:UpdateBudgetAction"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "ci_apply_guardrails" {
  name   = "guardrails-deny"
  role   = aws_iam_role.ci_apply.id
  policy = data.aws_iam_policy_document.ci_apply_guardrails.json
}
