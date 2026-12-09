# AgentCore for the M7 researcher (stage 7.4): the Runtime that runs the agent, the
# Gateway for its tools, the roles both run as, and the bucket the agent's code zip
# lives in. Prices and caps: docs/adr/0007.
#
# Spend is bounded in the app (runs a day, tokens, a dollar ledger, an 8-minute
# kill); this module adds the cheap half: sessions end after 60 s idle and 10 min
# in all (the defaults are 15 min and 8 h, and memory is billed until a session ends).
#
# The Runtime exists only once an agent package is named (var.agent_package_key):
# CreateAgentRuntime needs the code, and the code is built in jarvis-brain. Same
# pattern as the PC's certificate request: nothing is made until it is given.
#
# The Gateway is made with no targets. What serves the read-only vault tools is
# decided with the app (a Lambda, or an MCP server reachable from AWS), and none is
# invented here. Until then the agent reads the vault through the vector index.

locals {
  package_bucket = "jarvis-agent-package-${var.account_id}"
  runtime_on     = var.agent_package_key != ""

  # Same destination regions as modules/aws_bedrock_invoke (the eu.* profiles called
  # from eu-central-1). IAM checks the profile and the model in every destination.
  destinations = ["eu-central-1", "eu-north-1", "eu-west-1", "eu-west-3"]
  model_arns = concat(
    ["arn:aws:bedrock:${var.region}:${var.account_id}:inference-profile/${var.model_id}"],
    [for r in local.destinations : "arn:aws:bedrock:${r}::foundation-model/amazon.nova-lite-v1:0"],
    ["arn:aws:bedrock:${var.region}::foundation-model/amazon.titan-embed-text-v2:0"],
  )

  # Built from the names: the index ARN is only known after creation, and a policy
  # that is unknown at plan time is skipped by policy/bedrock_scope.rego.
  vector_index_arn = "arn:aws:s3vectors:${var.region}:${var.account_id}:bucket/${var.vector_bucket_name}/index/${var.vector_index_name}"

  log_groups = "arn:aws:logs:${var.region}:${var.account_id}:log-group:/aws/bedrock-agentcore/runtimes"

  # Both roles are assumed by the service, for this account's AgentCore resources.
  trust = {
    account = var.account_id
    source  = "arn:aws:bedrock-agentcore:${var.region}:${var.account_id}:*"
  }
}

# ---------------------------------------------------------- package bucket

# Private, versioned (a bad upload can be rolled back by version id), TLS only.
# Written by the owner with their own login (aws s3 cp); read by CreateAgentRuntime as the
# caller (the apply role). Nothing in the runtime's role touches it.
resource "aws_s3_bucket" "package" {
  bucket = local.package_bucket
}

resource "aws_s3_bucket_public_access_block" "package" {
  bucket                  = aws_s3_bucket.package.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "package" {
  bucket = aws_s3_bucket.package.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "package" {
  bucket = aws_s3_bucket.package.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3; a CMK is accepted-risk AVD-AWS-0132, see .trivyignore
    }
  }
}

resource "aws_s3_bucket_versioning" "package" {
  bucket = aws_s3_bucket.package.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "package" {
  bucket = aws_s3_bucket.package.id

  rule {
    id     = "old-package-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 2
    }
  }

  depends_on = [
    aws_s3_bucket_versioning.package,
    aws_s3_bucket_public_access_block.package,
    aws_s3_bucket_ownership_controls.package,
  ]
}

data "aws_iam_policy_document" "package_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.package.arn,
      "${aws_s3_bucket.package.arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "package" {
  bucket = aws_s3_bucket.package.id
  policy = data.aws_iam_policy_document.package_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.package]
}

# --------------------------------------------------------------- the roles

# Static trust policies (policy/iam_trust.rego): the AgentCore service, for this
# account's AgentCore resources only. The ARN pattern is the documented one: the
# runtime's and the gateway's ids don't exist before the role does.
data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["bedrock-agentcore.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.trust.account]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = [local.trust.source]
    }
  }
}

resource "aws_iam_role" "runtime" {
  name                 = "jarvis-infra-agentcore-runtime"
  description          = "The researcher agent's execution role: logs, Nova Lite and Titan V2, one gateway, one vector index (read). No SSM, no S3, no IAM."
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = "arn:aws:iam::${var.account_id}:policy/jarvis-infra-ci-workload-boundary"
  max_session_duration = 3600
}

data "aws_iam_policy_document" "runtime" {
  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogGroup", "logs:DescribeLogStreams"]
    resources = [local.log_groups, "${local.log_groups}/*"]
  }

  statement {
    sid       = "LogStreams"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_groups}/*:log-stream:*"]
  }

  statement {
    sid       = "FindLogGroups"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["arn:aws:logs:${var.region}:${var.account_id}:log-group:*"]
  }

  # Not resource-scoped by AWS (X-Ray and PutMetricData take no resource).
  statement {
    sid = "TracesAndMetrics"
    actions = [
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords",
      "xray:GetSamplingRules",
      "xray:GetSamplingTargets",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "AgentCoreMetrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["bedrock-agentcore"]
    }
  }

  # Full ARNs only (policy/bedrock_scope.rego): Nova Lite through the EU profile and
  # in its destination regions, and Titan V2 in-region.
  statement {
    sid       = "NovaLiteAndTitanV2"
    actions   = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
    resources = local.model_arns
  }

  # Read only. With returnMetadata the excerpt comes back, so GetVectors goes with
  # QueryVectors. No Put, Delete or List: only the server's identity writes the index.
  # NOTE: this role can read the index and the runtime has public egress, so a
  # prompt-injected researcher could send excerpts out. Accepted risk, docs/adr/0007.
  statement {
    sid       = "ReadTheVectorIndex"
    actions   = ["s3vectors:QueryVectors", "s3vectors:GetVectors"]
    resources = [local.vector_index_arn]
  }
}

resource "aws_iam_role_policy" "runtime" {
  name   = "agentcore-runtime"
  role   = aws_iam_role.runtime.id
  policy = data.aws_iam_policy_document.runtime.json
}

# A policy of its own, because the gateway's ARN is unknown until it exists and an
# unknown policy document is skipped by the Bedrock scope check (policy/bedrock_scope.rego).
# This way only this one statement goes unchecked, not the model permissions above.
data "aws_iam_policy_document" "runtime_gateway" {
  statement {
    sid       = "CallTheGateway"
    actions   = ["bedrock-agentcore:InvokeGateway"]
    resources = [aws_bedrockagentcore_gateway.this.gateway_arn]
  }
}

resource "aws_iam_role_policy" "runtime_gateway" {
  name   = "agentcore-gateway"
  role   = aws_iam_role.runtime.id
  policy = data.aws_iam_policy_document.runtime_gateway.json
}

# The gateway's own role carries no permissions until it has a target to call (a
# Lambda target needs lambda:InvokeFunction on that one function, and so on).
resource "aws_iam_role" "gateway" {
  name                 = "jarvis-infra-agentcore-gateway"
  description          = "The vault gateway's service role. No permissions until a target exists."
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = "arn:aws:iam::${var.account_id}:policy/jarvis-infra-ci-workload-boundary"
  max_session_duration = 3600
}

# ------------------------------------------------------------------ gateway

# IAM (SigV4) inbound: the callers are our own roles, no JWT issuer to run.
# Pricing is per call and there are no standing charges.
resource "aws_bedrockagentcore_gateway" "this" {
  name            = var.gateway_name
  description     = "Read-only vault tools for the Jarvis researcher (targets pending, see docs/adr/0007)."
  role_arn        = aws_iam_role.gateway.arn
  authorizer_type = "AWS_IAM"
  protocol_type   = "MCP"
}

# ------------------------------------------------------------------ runtime

resource "aws_bedrockagentcore_agent_runtime" "this" {
  count = local.runtime_on ? 1 : 0

  agent_runtime_name = var.runtime_name
  description        = "Jarvis researcher: one research job in, one cited note out."
  role_arn           = aws_iam_role.runtime.arn

  agent_runtime_artifact {
    code_configuration {
      runtime     = var.agent_python_runtime
      entry_point = var.agent_entry_point
      code {
        s3 {
          bucket     = aws_s3_bucket.package.bucket
          prefix     = var.agent_package_key
          version_id = var.agent_package_version_id == "" ? null : var.agent_package_version_id
        }
      }
    }
  }

  network_configuration {
    network_mode = "PUBLIC" # no VPC: the agent only calls AWS APIs and the web
  }

  protocol_configuration {
    server_protocol = "HTTP"
  }

  # The costly defaults are 900 s idle and 8 h. Memory is billed until the session ends.
  lifecycle_configuration {
    idle_runtime_session_timeout = var.idle_session_timeout_seconds
    max_lifetime                 = var.max_lifetime_seconds
  }

  # Not secret. AWS_REGION is set by the service itself.
  environment_variables = {
    MODEL_ID    = var.model_id
    GATEWAY_URL = aws_bedrockagentcore_gateway.this.gateway_url
  }

  depends_on = [aws_iam_role_policy.runtime, aws_iam_role_policy.runtime_gateway]
}
