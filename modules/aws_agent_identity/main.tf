# The AWS identity of the agent bridge (M7 stages 7.4 and 7.5): one certificate
# under the CA that aws_vps_identity made (same trust anchor, no second CA), one
# role, one Roles Anywhere profile. Why a new identity and not the server's role
# or an IAM key: docs/adr/0007.
#
#   agentbridge   jarvis-agent   a small container on the server (own network, own
#                                env group env/agent/, no other container holds it).
#                                Starts research runs, embeds notes, reads and
#                                writes the vector index. Terraform makes the key (it
#                                goes to SSM, like the PC bridge's).
#
# What a stolen key is worth: nothing off the server's IPs (the deny below). From the
# server: invoke Nova Lite and Titan, invoke one runtime, use one vector index. No SSM,
# no S3, no IAM. The worst case is spend, which the app caps (runs a day, a dollar
# ledger) and the budget alert reports.

locals {
  cn          = "jarvis-agent"
  role_name   = "jarvis-infra-jarvis-agent"
  boundary    = "arn:aws:iam::${var.account_id}:policy/jarvis-infra-ci-workload-boundary"
  cert_uses   = ["digital_signature", "client_auth"]
  destination = ["eu-central-1", "eu-north-1", "eu-west-1", "eu-west-3"]

  # Nova Lite through the EU profile (IAM checks the profile and the model in every
  # destination region) and Titan V2 in-region.
  # Built from the names: the index ARN is only known after creation, and a policy
  # that is unknown at plan time is skipped by policy/bedrock_scope.rego.
  vector_index_arn = "arn:aws:s3vectors:${var.region}:${var.account_id}:bucket/${var.vector_bucket_name}/index/${var.vector_index_name}"

  model_arns = concat(
    ["arn:aws:bedrock:${var.region}:${var.account_id}:inference-profile/eu.amazon.nova-lite-v1:0"],
    [for r in local.destination : "arn:aws:bedrock:${r}::foundation-model/amazon.nova-lite-v1:0"],
    ["arn:aws:bedrock:${var.region}::foundation-model/amazon.titan-embed-text-v2:0"],
  )
}

# ------------------------------------------------------------- certificate

locals {
  # One place to change the certificate key type (variable cert_key_type).
  cert_key = {
    ECDSA_P256 = { algorithm = "ECDSA", curve = "P256" }
    ECDSA_P384 = { algorithm = "ECDSA", curve = "P384" }
  }[var.cert_key_type]
}

resource "tls_private_key" "agent" {
  algorithm   = local.cert_key.algorithm
  ecdsa_curve = local.cert_key.curve
}

resource "tls_cert_request" "agent" {
  private_key_pem = tls_private_key.agent.private_key_pem

  subject {
    common_name  = local.cn
    organization = "jarvis"
  }
}

resource "tls_locally_signed_cert" "agent" {
  cert_request_pem      = tls_cert_request.agent.cert_request_pem
  ca_private_key_pem    = var.ca_private_key_pem
  ca_cert_pem           = var.ca_cert_pem
  validity_period_hours = var.client_cert_validity_hours
  early_renewal_hours   = 720
  allowed_uses          = local.cert_uses
}

# ------------------------------------------------------------------- trust

# Static (policy/iam_trust.rego): the exact trust anchor (M9 9.4), our issuer, exactly
# one certificate CN.
data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
    principals {
      type        = "Service"
      identifiers = ["rolesanywhere.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [var.trust_anchor_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Subject/CN"
      values   = [local.cn]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Issuer/CN"
      values   = [var.ca_common_name]
    }
  }
}

# -------------------------------------------------------------------- role

resource "aws_iam_role" "agent" {
  name                 = local.role_name
  description          = "The agentbridge container on the server via IAM Roles Anywhere: Nova Lite and Titan V2, one AgentCore runtime, one vector index. From the server's IPs only."
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = local.boundary
  max_session_duration = 3600
}

data "aws_iam_policy_document" "agent" {
  # Full ARNs, never a wildcard (policy/bedrock_scope.rego).
  statement {
    sid       = "NovaLiteAndTitanV2"
    actions   = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
    resources = local.model_arns
  }

  statement {
    sid = "UseTheVectorIndex"
    actions = [
      "s3vectors:PutVectors",
      "s3vectors:GetVectors",
      "s3vectors:QueryVectors",
      "s3vectors:ListVectors",
      "s3vectors:DeleteVectors",
      "s3vectors:GetIndex",
    ]
    resources = [local.vector_index_arn]
  }
}

# The load-bearing control, as for the server's role: a stolen certificate (or the
# CA key in state) yields credentials that do nothing off the server. Calls AWS
# makes on our behalf don't come from our IP. Role policy only: the session policy
# leaves it out (the CIDRs come from the server, which needs the profile: a cycle),
# and a session policy only narrows, so the role's deny still applies in full.
data "aws_iam_policy_document" "agent_role" {
  source_policy_documents = [data.aws_iam_policy_document.agent.json]

  statement {
    sid       = "DenyOffServer"
    effect    = "Deny"
    actions   = ["*"]
    resources = ["*"]
    condition {
      test     = "NotIpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_source_cidrs
    }
    condition {
      test     = "BoolIfExists"
      variable = "aws:ViaAWSService"
      values   = ["false"]
    }
  }
}

resource "aws_iam_role_policy" "agent" {
  name   = "agent-bridge"
  role   = aws_iam_role.agent.id
  policy = data.aws_iam_policy_document.agent_role.json
}

# Start a run, and end its session early (memory is billed until the session ends).
# IAM takes the runtime ARN for the runtime and its DEFAULT endpoint for the call.
# A policy of its own, and only once the runtime exists: its ARN is unknown until then,
# and an unknown policy document is skipped by policy/bedrock_scope.rego, which must
# not happen to the model permissions in the policy above.
data "aws_iam_policy_document" "runtime_invoke" {
  count = var.runtime_enabled ? 1 : 0

  statement {
    sid       = "RunTheResearcher"
    actions   = ["bedrock-agentcore:InvokeAgentRuntime", "bedrock-agentcore:StopRuntimeSession"]
    resources = [var.runtime_arn, "${var.runtime_arn}/runtime-endpoint/DEFAULT"]
  }
}

resource "aws_iam_role_policy" "runtime_invoke" {
  count = var.runtime_enabled ? 1 : 0

  name   = "agent-runtime-invoke"
  role   = aws_iam_role.agent.id
  policy = data.aws_iam_policy_document.runtime_invoke[0].json
}

# Everything the role may do, as one document: the same two policies as above.
data "aws_iam_policy_document" "session" {
  source_policy_documents = concat(
    [data.aws_iam_policy_document.agent.json],
    var.runtime_enabled ? [data.aws_iam_policy_document.runtime_invoke[0].json] : [],
  )
}

resource "aws_rolesanywhere_profile" "agent" {
  name             = local.cn
  enabled          = true
  role_arns        = [aws_iam_role.agent.arn]
  duration_seconds = 3600

  # M9 9.4: the role policy again as a session policy, so a mistake in either one
  # alone can't widen what the credentials do. The STS limit is 2048 characters of
  # plain text; the plan fails here, before any credential breaks, if it grows past it.
  session_policy = data.aws_iam_policy_document.session.json

  lifecycle {
    precondition {
      condition     = length(jsonencode(jsondecode(data.aws_iam_policy_document.session.json))) <= 2048
      error_message = "The session policy is over the 2048-character STS limit: shorten the role policy."
    }
  }
}
