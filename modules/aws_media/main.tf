# The media bucket of the PC edge worker (docs/adr/0006, M5): renders the PC
# uploads for the phone, images Instagram fetches, the nightly vault bundle and
# the PC's health file. Private, always: nothing here is ever served by the
# bucket itself; the phone and Instagram get short-lived presigned URLs.
#
#   ig/<post-id>/<n>.jpg              expires after ig_expire_days (1)
#   renders/<job-id>/<file>           expires after renders_expire_days (14)
#   backup/vault-YYYY-MM-DD.bundle    expires after backup_expire_days (30)
#   state/pc-health.json              overwritten in place, no expiry
#   state/jobs/<job-id>.json          worker status (started, done, failed), expires after job_status_expire_days (14)
#
# Not versioned: backup objects are date-stamped (nothing is overwritten) and
# versions would only keep deleted renders billing after their lifecycle ran.
# Who may read or write which prefix is the job of the roles' own policies
# (the PC and bridge identities), not of this bucket's policy.

locals {
  bucket_name = "${var.name_prefix}-${var.account_id}"
}

resource "aws_s3_bucket" "this" {
  bucket = local.bucket_name

  # The vault backups live here: destroying the bucket is a deliberate act.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ACLs off: every object belongs to the bucket owner, access is IAM only.
resource "aws_s3_bucket_ownership_controls" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3; a CMK is accepted-risk AVD-AWS-0132, see .trivyignore
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    id     = "ig-images"
    status = "Enabled"
    filter {
      prefix = "ig/"
    }
    expiration {
      days = var.ig_expire_days
    }
  }

  rule {
    id     = "renders"
    status = "Enabled"
    filter {
      prefix = "renders/"
    }
    expiration {
      days = var.renders_expire_days
    }
  }

  # The worker's status objects (state/jobs/<job-id>.json) are only read while a
  # job is fresh. The rest of state/ (pc-health.json) is overwritten in place.
  rule {
    id     = "job-status"
    status = "Enabled"
    filter {
      prefix = "state/jobs/"
    }
    expiration {
      days = var.job_status_expire_days
    }
  }

  rule {
    id     = "vault-backups"
    status = "Enabled"
    filter {
      prefix = "backup/"
    }
    expiration {
      days = var.backup_expire_days
    }
  }

  # Whole bucket, so it also covers state/ (pc-health.json never expires).
  rule {
    id     = "abort-incomplete-multipart"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = var.abort_multipart_days
    }
  }

  # The public access block and ownership controls land first, so the bucket
  # is never briefly open between its creation and the settings below.
  depends_on = [
    aws_s3_bucket_public_access_block.this,
    aws_s3_bucket_ownership_controls.this,
  ]
}

data "aws_iam_policy_document" "bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.this.arn,
      "${aws_s3_bucket.this.arn}/*",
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

resource "aws_s3_bucket_policy" "this" {
  bucket = aws_s3_bucket.this.id
  policy = data.aws_iam_policy_document.bucket.json

  depends_on = [aws_s3_bucket_public_access_block.this]
}
