# The server's AWS identity: IAM Roles Anywhere with a private CA of our own.
# Why this shape, where each key lives and what it is worth: docs/adr/0003.
#
#   server: client key + cert --CreateSession--> Roles Anywhere (trust anchor = our CA)
#           --> 1-hour credentials for the jarvis-vps role
#           --> ssm:GetParameter* under var.ssm_prefix only, from the server's IPs only

locals {
  role_name        = "jarvis-infra-${var.name}"
  boundary_arn     = "arn:aws:iam::${var.account_id}:policy/jarvis-infra-ci-workload-boundary"
  ca_common_name   = "jarvis-rolesanywhere-ca"
  param_arn_prefix = "arn:aws:ssm:${var.region}:${var.account_id}:parameter${var.ssm_prefix}"
}

# ------------------------------------------------------------------- the CA

locals {
  # One place to change the certificate key type (variable cert_key_type).
  cert_key = {
    ECDSA_P256 = { algorithm = "ECDSA", curve = "P256" }
    ECDSA_P384 = { algorithm = "ECDSA", curve = "P384" }
  }[var.cert_key_type]
}

# The CA key exists only in Terraform state (S3, encrypted, versioned). It signs
# one certificate, for one CN, and that certificate is worth nothing off the
# server's IPs (see the deny in the role policy below).
resource "tls_private_key" "ca" {
  algorithm   = local.cert_key.algorithm
  ecdsa_curve = local.cert_key.curve
}

resource "tls_self_signed_cert" "ca" {
  private_key_pem       = tls_private_key.ca.private_key_pem
  is_ca_certificate     = true
  validity_period_hours = 87600 # 10 years; the anchor, not a credential
  allowed_uses          = ["cert_signing", "crl_signing", "digital_signature"]

  subject {
    common_name  = local.ca_common_name
    organization = "jarvis"
  }
}

# --------------------------------------------------------- the server's cert

resource "tls_private_key" "client" {
  algorithm   = local.cert_key.algorithm
  ecdsa_curve = local.cert_key.curve
}

resource "tls_cert_request" "client" {
  private_key_pem = tls_private_key.client.private_key_pem

  subject {
    common_name  = var.name
    organization = "jarvis"
  }
}

# Renewal keeps the same key: a plan inside the last 30 days shows this cert
# being replaced, and the apply writes the new one to SSM, where the server
# (still holding the old, valid one) fetches it. No rebuild needed.
resource "tls_locally_signed_cert" "client" {
  cert_request_pem      = tls_cert_request.client.cert_request_pem
  ca_private_key_pem    = tls_private_key.ca.private_key_pem
  ca_cert_pem           = tls_self_signed_cert.ca.cert_pem
  validity_period_hours = var.client_cert_validity_hours
  early_renewal_hours   = 720
  allowed_uses          = ["digital_signature", "client_auth"]
}

# --------------------------------------------------------- Roles Anywhere

resource "aws_rolesanywhere_trust_anchor" "this" {
  name    = "jarvis-${var.name}"
  enabled = true

  source {
    source_type = "CERTIFICATE_BUNDLE"
    source_data {
      x509_certificate_data = tls_self_signed_cert.ca.cert_pem
    }
  }
}

# M9 9.2 (docs/adr/0008): the second anchor, from the offline CA's certificate.
# Terraform holds no key for it and signs nothing under it: leaf certificates are
# signed offline (scripts/sign-csr.sh). Same CN as the old CA, so the trust
# policies' issuer condition does not change; their SourceArn (trust-anchor/*)
# already accepts it. The old anchor stays enabled until each identity is proven.
resource "aws_rolesanywhere_trust_anchor" "offline" {
  count   = var.offline_ca_cert_pem == "" ? 0 : 1
  name    = "jarvis-${var.name}-offline"
  enabled = true

  source {
    source_type = "CERTIFICATE_BUNDLE"
    source_data {
      x509_certificate_data = "${trimspace(replace(var.offline_ca_cert_pem, "\r", ""))}\n"
    }
  }
}

# M9 9.3: the CRL for the offline anchor is NOT Terraform-managed (the aws provider
# has no CRL resource): Eyal imports it with the CLI, see scripts/make-crl.sh.

# Trust policy (policy/iam_trust.rego rejects ones unknown at plan time, and
# ci-apply may never edit a trust policy after creation). aws:SourceArn is pinned
# to the exact ARNs of this identity's anchors (M9 9.4; the ids are known from
# state once the anchors exist, so a role whose list changes is rejected as
# unknown: create the anchor first, then run the Eyal-run trust apply,
# docs/runbooks/trust-policy-change.md), and the certificate to exactly our issuer and CN.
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
      values   = compact([aws_rolesanywhere_trust_anchor.this.arn, one(aws_rolesanywhere_trust_anchor.offline[*].arn)])
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Subject/CN"
      values   = [var.name]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Issuer/CN"
      values   = [local.ca_common_name]
    }
  }
}

resource "aws_iam_role" "this" {
  name                 = local.role_name
  description          = "${var.name} (Hetzner) via IAM Roles Anywhere: read ${var.ssm_prefix}/* only, from the server's IPs only."
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = local.boundary_arn
  max_session_duration = 3600
}

data "aws_iam_policy_document" "permissions" {
  statement {
    sid     = "ReadAppParameters"
    actions = ["ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath"]
    # The path itself is the resource of GetParametersByPath.
    resources = [local.param_arn_prefix, "${local.param_arn_prefix}/*"]
  }

  # SecureString uses the AWS managed aws/ssm key. Decrypt only through SSM and
  # only for parameters under the prefix (SSM puts the parameter ARN in the
  # encryption context).
  statement {
    sid       = "DecryptThroughSsmOnly"
    actions   = ["kms:Decrypt"]
    resources = ["arn:aws:kms:${var.region}:${var.account_id}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "kms:EncryptionContext:PARAMETER_ARN"
      values   = ["${local.param_arn_prefix}/*"]
    }
  }
}

# The load-bearing control: a stolen certificate (or the CA key, which sits in
# Terraform state) yields credentials that do nothing anywhere but the server.
# Calls SSM makes to KMS on our behalf come from AWS, not from our IP.
# Role policy only. The profile's session policy leaves this deny out: the CIDRs
# come from the server, which needs the profile (a dependency cycle). A session
# policy only narrows, so the role's deny still applies in full.
data "aws_iam_policy_document" "role" {
  source_policy_documents = [data.aws_iam_policy_document.permissions.json]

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

resource "aws_iam_role_policy" "this" {
  name   = "read-app-parameters"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.role.json
}

resource "aws_rolesanywhere_profile" "this" {
  name             = "jarvis-${var.name}"
  enabled          = true
  role_arns        = [aws_iam_role.this.arn]
  duration_seconds = 3600

  # M9 9.4: the role policy again as a session policy, so a mistake in either one
  # alone can't widen what the credentials do. The STS limit is 2048 characters of
  # plain text; the plan fails here, before any credential breaks, if it grows past it.
  session_policy = data.aws_iam_policy_document.permissions.json

  lifecycle {
    precondition {
      condition     = length(jsonencode(jsondecode(data.aws_iam_policy_document.permissions.json))) <= 2048
      error_message = "The session policy is over the 2048-character STS limit: shorten the role policy."
    }
  }
}

# --------------------------------------------------- M9 9.7 compromise drill
# A role with NO permissions (no policy attached, nothing to steal) that only the
# throwaway CN jarvis-drill can assume. The trust is pinned to the exact offline
# anchor's ARN (the drill must test the real path): the offline anchor must exist
# first (offline_ca_cert_pem set and applied), else the policy is unknown at plan
# time and policy/iam_trust.rego rejects it.
data "aws_iam_policy_document" "drill_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
    principals {
      type        = "Service"
      identifiers = ["rolesanywhere.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = compact([one(aws_rolesanywhere_trust_anchor.offline[*].arn)])
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Subject/CN"
      values   = ["jarvis-drill"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Issuer/CN"
      values   = [local.ca_common_name]
    }
  }
}

resource "aws_iam_role" "drill" {
  count                = var.drill_enabled ? 1 : 0
  name                 = "jarvis-infra-drill"
  description          = "M9 9.7 drill: no permissions at all. Exists only while drill_enabled is true."
  assume_role_policy   = data.aws_iam_policy_document.drill_trust.json
  permissions_boundary = local.boundary_arn
  max_session_duration = 3600

  lifecycle {
    precondition {
      condition     = length(aws_rolesanywhere_trust_anchor.offline) == 1
      error_message = "drill_enabled needs the offline trust anchor: set offline_ca_cert_pem and apply it first."
    }
  }
}

resource "aws_rolesanywhere_profile" "drill" {
  count            = var.drill_enabled ? 1 : 0
  name             = "jarvis-drill"
  enabled          = true
  role_arns        = [aws_iam_role.drill[0].arn]
  duration_seconds = 900
}
