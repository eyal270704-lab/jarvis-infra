# Bedrock InvokeModel for the M6 router eval: Amazon Nova Micro and Nova Lite, and
# the default Nova prompt router. Attached to roles that already exist; it creates
# no identity. Every resource is a full ARN (policy/bedrock_scope.rego rejects
# wildcards).
#
# From eu-central-1 these models are called through the EU cross-region inference
# profiles, and IAM then checks the profile AND the foundation model in each
# destination region. The Nova Micro model ARNs are usable only through our own
# profile (bedrock:InferenceProfileArn), never invoked directly.
#
# Nova Lite and Nova Pro models carry no such condition: a call through the prompt
# router is denied under it (AccessDeniedException on the Lite model, seen on the
# first call, 2026-12-08). So these roles can also invoke those two models
# directly in the destination regions.
#
# Nova Pro is here only because the default Nova router chooses between Nova Lite
# and Nova Pro. IAM can't limit it to calls that come through the router, so a
# holder of these credentials can also call the Nova Pro profile itself. To take the
# router (and Nova Pro) out, drop IprDefaultNovaRouter and the Pro models, and put
# the Lite models back under the profile condition.

locals {
  # Destination regions of the eu.amazon.nova-* profiles when called from
  # eu-central-1 (Bedrock model cards).
  destinations = ["eu-central-1", "eu-north-1", "eu-west-1", "eu-west-3"]

  profile = {
    for m in ["micro", "lite", "pro"] :
    m => "arn:aws:bedrock:${var.region}:${var.account_id}:inference-profile/eu.amazon.nova-${m}-v1:0"
  }
  models = {
    for m in ["micro", "lite", "pro"] :
    m => [for r in local.destinations : "arn:aws:bedrock:${r}::foundation-model/amazon.nova-${m}-v1:0"]
  }

  prompt_router = "arn:aws:bedrock:${var.region}:${var.account_id}:default-prompt-router/amazon.nova:1"
}

data "aws_iam_policy_document" "invoke" {
  statement {
    sid       = "NovaProfiles"
    actions   = ["bedrock:InvokeModel"]
    resources = [local.profile["micro"], local.profile["lite"]]
  }

  statement {
    sid       = "NovaMicroThroughItsProfile"
    actions   = ["bedrock:InvokeModel"]
    resources = local.models["micro"]
    condition {
      test     = "StringEquals"
      variable = "bedrock:InferenceProfileArn"
      values   = [local.profile["micro"]]
    }
  }

  statement {
    sid       = "IprDefaultNovaRouter"
    actions   = ["bedrock:InvokeModel"]
    resources = [local.prompt_router, local.profile["pro"]]
  }

  statement {
    sid       = "NovaLiteAndProModels"
    actions   = ["bedrock:InvokeModel"]
    resources = concat(local.models["lite"], local.models["pro"])
  }
}

resource "aws_iam_role_policy" "invoke" {
  for_each = var.role_names

  name   = "bedrock-invoke-nova"
  role   = each.value
  policy = data.aws_iam_policy_document.invoke.json
}
