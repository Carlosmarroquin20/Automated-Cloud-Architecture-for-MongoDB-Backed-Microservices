# Remote state bucket (ADR-0005).
#
# Locking uses the S3 backend's native lockfile, a conditional write
# (If-None-Match) of <key>.tflock, so no DynamoDB table is needed. Versioning
# keeps every superseded state for recovery after a bad apply. Objects use
# SSE-S3: a customer managed KMS key would add a monthly charge, against the
# zero-cost ceiling, and the backend's encrypt flag requests SSE-S3 explicitly
# unless a key is configured.

# Server access logging is not enabled: it needs a second bucket with its own
# retention and protections, and delivers records on a best-effort basis.
# Audit-grade records of object access come from CloudTrail data events, an
# account-level control outside this stack.
#trivy:ignore:AWS-0089
resource "aws_s3_bucket" "state" {
  bucket = local.state_bucket_name

  # Losing the bucket loses every stack's state; deletion requires removing
  # this guard in a reviewed change first.
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id

  # ACLs are disabled; access is governed only by IAM and the bucket policy.
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

# SSE-S3 by decision (see the header and ADR-0005): a customer managed key
# costs a monthly fee per key, against the zero-cost ceiling.
#trivy:ignore:AWS-0132
resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  # Superseded versions expire after the retention window; the current state of
  # every stack is never expired.
  rule {
    id     = "expire-superseded-state"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_state_retention_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}

# State holds every managed attribute, including sensitive ones, so it is only
# ever read over TLS 1.2 or later.
data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [local.state_bucket_arn, "${local.state_bucket_arn}/*"]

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

  statement {
    sid       = "DenyOutdatedTls"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [local.state_bucket_arn, "${local.state_bucket_arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "NumericLessThan"
      variable = "s3:TlsVersion"
      values   = ["1.2"]
    }
  }
}

# Not applied to the emulator: Moto ignores the Condition element of bucket
# policies, so each conditional deny above would deny every request. The
# document is verified offline by the bootstrap tests instead.
resource "aws_s3_bucket_policy" "state" {
  count = var.aws_emulator ? 0 : 1

  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}
