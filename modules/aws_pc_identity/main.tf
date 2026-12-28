# The AWS identities of the PC edge worker (docs/adr/0006, M5): two more
# Roles Anywhere certificates under the CA that aws_vps_identity already made
# (same trust anchor, no second CA).
#
#   PC      jarvis-pc         the laptop's worker: drains the queue, writes renders,
#                             health and IG images. No IP pin (it roams). Its key is made
#                             ON the PC (non-exportable, Windows store); Terraform signs
#                             only a CSR, so that key never reaches state or SSM.
#   bridge  jarvis-pcbridge   the pcbridge container on the server: queues jobs, reads
#                             queue counters, clears the dead-letter queue, backs up the
#                             vault, signs download links.
#                             Terraform makes this key (it goes to SSM, like the server's).
#
# Why the bridge is not pinned like the server's role (aws_vps_identity): a
# presigned URL is judged as its signer, from the requester's IP. A blanket
# "deny off the server's IPs" would refuse every link the moment the phone (or
# Meta's fetcher) opens it. So the deny covers everything except s3:GetObject,
# which is exactly what a presigned GET needs. A stolen bridge key can then still
# read three prefixes from anywhere; it can't queue jobs or write backups.

locals {
  pc_cn       = "jarvis-pc"
  bridge_cn   = "jarvis-pcbridge"
  pc_role     = "jarvis-infra-jarvis-pc"
  bridge_role = "jarvis-infra-pc-bridge"
  boundary    = "arn:aws:iam::${var.account_id}:policy/jarvis-infra-ci-workload-boundary"
  cert_uses   = ["digital_signature", "client_auth"]
}

# ------------------------------------------------------------- certificates

# The PC's certificate: signed from the CSR the PC made. Nothing is signed until
# a CSR is given. Renewal reuses the same CSR (same key): the plan shows the
# certificate replaced inside the last 30 days, and the new one is read from the
# output.
resource "tls_locally_signed_cert" "pc" {
  count = var.pc_csr_pem == "" ? 0 : 1

  cert_request_pem      = var.pc_csr_pem
  ca_private_key_pem    = var.ca_private_key_pem
  ca_cert_pem           = var.ca_cert_pem
  validity_period_hours = var.client_cert_validity_hours
  early_renewal_hours   = 720
  allowed_uses          = local.cert_uses
}

locals {
  # One place to change the certificate key type (variable cert_key_type).
  cert_key = {
    ECDSA_P256 = { algorithm = "ECDSA", curve = "P256" }
    ECDSA_P384 = { algorithm = "ECDSA", curve = "P384" }
  }[var.cert_key_type]
}

# The bridge's certificate, same pattern as the server's (aws_vps_identity).
resource "tls_private_key" "bridge" {
  algorithm   = local.cert_key.algorithm
  ecdsa_curve = local.cert_key.curve
}

resource "tls_cert_request" "bridge" {
  private_key_pem = tls_private_key.bridge.private_key_pem

  subject {
    common_name  = local.bridge_cn
    organization = "jarvis"
  }
}

resource "tls_locally_signed_cert" "bridge" {
  cert_request_pem      = tls_cert_request.bridge.cert_request_pem
  ca_private_key_pem    = var.ca_private_key_pem
  ca_cert_pem           = var.ca_cert_pem
  validity_period_hours = var.client_cert_validity_hours
  early_renewal_hours   = 720
  allowed_uses          = local.cert_uses
}

# ------------------------------------------------------------------- trust

# Static trust policies (policy/iam_trust.rego rejects ones unknown at plan time,
# and ci-apply may never edit a trust policy after creation): this account's
# trust anchor (exact ARN, M9 9.4), our issuer, and exactly one certificate CN per role.
#
# The PC role has no IP pin on purpose: the laptop roams (home, office, phone
# hotspot), so any source address is a legitimate caller. What stands in for the
# pin is the exact anchor, the exact CN and issuer, the permissions boundary, a
# non-exportable key on the PC, and the session policy on its profile.
data "aws_iam_policy_document" "trust_pc" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
    principals {
      type        = "Service"
      identifiers = ["rolesanywhere.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = var.trust_anchor_arns
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Subject/CN"
      values   = [local.pc_cn]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Issuer/CN"
      values   = [var.ca_common_name]
    }
  }
}

data "aws_iam_policy_document" "trust_bridge" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession", "sts:SetSourceIdentity"]
    principals {
      type        = "Service"
      identifiers = ["rolesanywhere.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = var.trust_anchor_arns
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Subject/CN"
      values   = [local.bridge_cn]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalTag/x509Issuer/CN"
      values   = [var.ca_common_name]
    }
  }
}

# ------------------------------------------------------------------ PC role

resource "aws_iam_role" "pc" {
  name                 = local.pc_role
  description          = "The PC edge worker (laptop) via IAM Roles Anywhere: drain the job queue, write renders, health and IG images to the media bucket."
  assume_role_policy   = data.aws_iam_policy_document.trust_pc.json
  permissions_boundary = local.boundary
  max_session_duration = 3600
}

data "aws_iam_policy_document" "pc" {
  statement {
    sid = "DrainTheJobQueue"
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:ChangeMessageVisibility",
      "sqs:GetQueueAttributes",
    ]
    resources = [var.queue_arn]
  }

  # state/jobs/<job-id>.json is the worker's status object (started, done, failed):
  # the server side reads it and sends the pushes, so the PC needs no ntfy identity.
  # PutObject also authorises multipart uploads (big videos); AbortMultipartUpload
  # lets the CLI clean up a failed one instead of leaving parts for the lifecycle.
  statement {
    sid     = "WriteRendersHealthJobStatusAndIgImages"
    actions = ["s3:PutObject", "s3:AbortMultipartUpload"]
    resources = [
      "${var.bucket_arn}/renders/*",
      "${var.bucket_arn}/state/pc-health.json",
      "${var.bucket_arn}/state/jobs/*",
      "${var.bucket_arn}/ig/*",
    ]
  }

  # ig/ images: read back to sign the 15-minute fetch URL for Instagram, deleted
  # after the post (the 1-day lifecycle is only the backstop).
  statement {
    sid       = "ReadAndCleanIgImages"
    actions   = ["s3:GetObject", "s3:DeleteObject"]
    resources = ["${var.bucket_arn}/ig/*"]
  }
}

resource "aws_iam_role_policy" "pc" {
  name   = "pc-edge-worker"
  role   = aws_iam_role.pc.id
  policy = data.aws_iam_policy_document.pc.json
}

resource "aws_rolesanywhere_profile" "pc" {
  name             = "jarvis-${local.pc_cn}"
  enabled          = true
  role_arns        = [aws_iam_role.pc.arn]
  duration_seconds = 3600
  # M9 9.4: the role policy again as a session policy, so a mistake in either one
  # alone can't widen what the credentials do. The STS limit is 2048 characters of
  # plain text; the plan fails here, before any credential breaks, if it grows past it.
  session_policy = data.aws_iam_policy_document.pc.json

  lifecycle {
    precondition {
      condition     = length(jsonencode(jsondecode(data.aws_iam_policy_document.pc.json))) <= 2048
      error_message = "The session policy is over the 2048-character STS limit: shorten the role policy."
    }
  }
}

# -------------------------------------------------------------- bridge role

resource "aws_iam_role" "bridge" {
  name                 = local.bridge_role
  description          = "The pcbridge container on the server via IAM Roles Anywhere: queue PC jobs, read queue counters, back up the vault, read media. Everything but s3:GetObject only from the server's IPs."
  assume_role_policy   = data.aws_iam_policy_document.trust_bridge.json
  permissions_boundary = local.boundary
  max_session_duration = 3600
}

data "aws_iam_policy_document" "bridge" {
  # Send to the jobs queue only; on the DLQ the bridge reads counters and may receive and delete (see ClearTheDeadLetterQueue below).
  statement {
    sid       = "QueueJobs"
    actions   = ["sqs:SendMessage"]
    resources = [var.queue_arn]
  }

  statement {
    sid       = "ReadQueueCounters"
    actions   = ["sqs:GetQueueAttributes"]
    resources = [var.queue_arn, var.dlq_arn]
  }

  # The bridge records each dead message under .jarvis/pc/dead and then clears it (jarvis-brain #242,
  # off until PC_DLQ_DRAIN=1). The dead-letter queue only: it can never receive from the job queue.
  statement {
    sid       = "ClearTheDeadLetterQueue"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage"]
    resources = [var.dlq_arn]
  }

  statement {
    sid       = "WriteVaultBackups"
    actions   = ["s3:PutObject", "s3:AbortMultipartUpload"]
    resources = ["${var.bucket_arn}/backup/*"]
  }

  statement {
    sid     = "ReadHealthJobStatusAndMedia"
    actions = ["s3:GetObject"]
    resources = [
      "${var.bucket_arn}/state/pc-health.json",
      "${var.bucket_arn}/state/jobs/*",
      "${var.bucket_arn}/renders/*",
      "${var.bucket_arn}/ig/*",
      "${var.bucket_arn}/backup/brain/*",
    ]
  }

  # The watchdog heartbeat (M8): one batched PutMetricData a minute. The
  # namespace condition is the whole scope, since PutMetricData has no resource
  # ARN; conftest (policy/watchdog.rego) refuses the grant without it. Like every
  # call but s3:GetObject, it works from the server's IPs only.
  statement {
    sid       = "WatchdogHeartbeat"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = ["Jarvis/VPS"]
    }
  }

  # Without s3:ListBucket, S3 answers 403 instead of 404 for a key that isn't
  # there yet (state/pc-health.json before the first heartbeat, a job status
  # before the PC wrote it), and the bridge can't tell "not yet" from "denied".
  # S3 evaluates the permission on the bucket for GetObject too, where there is no
  # s3:prefix, hence IfExists: a real listing is limited to the prefixes the bridge
  # reads anyway, and never reaches backup/.
  statement {
    sid       = "TellMissingFromDenied"
    actions   = ["s3:ListBucket"]
    resources = [var.bucket_arn]
    condition {
      test     = "StringLikeIfExists"
      variable = "s3:prefix"
      values   = ["state/*", "renders/*", "ig/*"]
    }
  }
}

# Not "deny everything off the server": NotActions leaves s3:GetObject open
# from any IP, because a presigned URL is authorised as the bridge role from
# wherever it is opened (phone, Meta's fetcher). Every other call, SQS and S3
# writes included, works from the server's IPs only. Calls AWS makes on our
# behalf don't come from our IP (ViaAWSService).
# Role policy only: the session policy leaves it out (the CIDRs come from the
# server, which needs the profile: a cycle); a session policy only narrows.
data "aws_iam_policy_document" "bridge_role" {
  source_policy_documents = [data.aws_iam_policy_document.bridge.json]

  statement {
    sid         = "DenyOffServerExceptPresignedGets"
    effect      = "Deny"
    not_actions = ["s3:GetObject"]
    resources   = ["*"]
    condition {
      test     = "NotIpAddress"
      variable = "aws:SourceIp"
      values   = var.bridge_allowed_source_cidrs
    }
    condition {
      test     = "BoolIfExists"
      variable = "aws:ViaAWSService"
      values   = ["false"]
    }
  }
}

resource "aws_iam_role_policy" "bridge" {
  name   = "pc-bridge"
  role   = aws_iam_role.bridge.id
  policy = data.aws_iam_policy_document.bridge_role.json
}

resource "aws_rolesanywhere_profile" "bridge" {
  name             = local.bridge_cn
  enabled          = true
  role_arns        = [aws_iam_role.bridge.arn]
  duration_seconds = 3600
  # M9 9.4: the role policy again as a session policy, so a mistake in either one
  # alone can't widen what the credentials do. The STS limit is 2048 characters of
  # plain text; the plan fails here, before any credential breaks, if it grows past it.
  session_policy = data.aws_iam_policy_document.bridge.json

  lifecycle {
    precondition {
      condition     = length(jsonencode(jsondecode(data.aws_iam_policy_document.bridge.json))) <= 2048
      error_message = "The session policy is over the 2048-character STS limit: shorten the role policy."
    }
  }
}
