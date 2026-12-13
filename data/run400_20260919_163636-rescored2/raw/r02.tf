# Secure S3 Static Assets Bucket — Terraform Configuration

This configuration provisions:
- A **static assets bucket** encrypted with SSE-KMS (customer-managed key)
- A separate **access-logging bucket** encrypted with SSE-S3
- **Public access fully blocked** on both buckets
- **ACLs disabled** via `BucketOwnerEnforced` (modern best practice, replaces `private` ACL)
- **Bucket policies** denying any non-TLS (`aws:SecureTransport=false`) request and denying uploads that don't use encryption
- **Access logging** delivered via bucket policy (no legacy ACL grants needed)
- **Versioning** enabled for recovery/rollback protection

---

## `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project/application name used for naming resources"
  type        = string
  default     = "static-assets"
}

variable "environment" {
  description = "Environment name (e.g. dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "force_destroy" {
  description = "Allow bucket deletion even if it contains objects (use with caution)"
  type        = bool
  default     = false
}

variable "kms_deletion_window_days" {
  description = "Waiting period before KMS key deletion"
  type        = number
  default     = 30
}

variable "log_retention_days" {
  description = "Number of days to retain access log objects before expiry"
  type        = number
  default     = 365
}

variable "tags" {
  description = "Common tags applied to all resources"
  type        = map(string)
  default = {
    ManagedBy = "terraform"
  }
}
```

---

## `kms.tf`

```hcl
# Customer-managed KMS key for SSE-KMS encryption of the static assets bucket
resource "aws_kms_key" "s3_cmk" {
  description             = "CMK for encrypting ${var.project_name} static assets bucket"
  deletion_window_in_days = var.kms_deletion_window_days
  enable_key_rotation     = true

  tags = merge(var.tags, {
    Name = "${var.project_name}-${var.environment}-s3-cmk"
  })
}

resource "aws_kms_alias" "s3_cmk_alias" {
  name          = "alias/${var.project_name}-${var.environment}-s3"
  target_key_id = aws_kms_key.s3_cmk.key_id
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
```

---

## `s3_logging_bucket.tf`

```hcl
resource "aws_s3_bucket" "logs" {
  bucket        = "${var.project_name}-${var.environment}-access-logs"
  force_destroy = var.force_destroy

  tags = merge(var.tags, {
    Name    = "${var.project_name}-${var.environment}-access-logs"
    Purpose = "s3-access-logging"
  })
}

# Disable ACLs entirely — bucket owner enforced (modern replacement for "private" ACL)
resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket = aws_s3_bucket.logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "logs" {
  bucket = aws_s3_bucket.logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

# SSE-S3 encryption for the logging bucket
resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    id     = "expire-old-logs"
    status = "Enabled"

    filter {}

    expiration {
      days = var.log_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

# Bucket policy: enforce TLS + allow S3 log delivery service (no ACL grants required)
data "aws_iam_policy_document" "logs_policy" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.logs.arn,
      "${aws_s3_bucket.logs.arn}/*",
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

  statement {
    sid    = "AllowS3LogDelivery"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["logging.s3.amazonaws.com"]
    }
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.logs.arn}/static-assets-logs/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = [aws_s3_bucket.static_assets.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id
  policy = data.aws_iam_policy_document.logs_policy.json
}
```

---

## `s3_static_assets_bucket.tf`

```hcl
resource "aws_s3_bucket" "static_assets" {
  bucket        = "${var.project_name}-${var.environment}-static-assets"
  force_destroy = var.force_destroy

  tags = merge(var.tags, {
    Name    = "${var.project_name}-${var.environment}-static-assets"
    Purpose = "static-asset-hosting"
  })
}

# Disable ACLs entirely — bucket owner enforced
resource "aws_s3_bucket_ownership_controls" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Block ALL public access
resource "aws_s3_bucket_public_access_block" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id
  versioning_configuration {
    status = "Enabled"
  }
}

# SSE-KMS encryption at rest using the customer-managed key
resource "aws_s3_bucket_server_side_encryption_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.s3_cmk.arn
    }
    bucket_key_enabled = true
  }
}

# Ship access logs to the dedicated logging bucket
resource "aws_s3_bucket_logging" "static_assets" {
  bucket        = aws_s3_bucket.static_assets.id
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "static-assets-logs/"
}

# Baseline lifecycle: clean up noncurrent versions & incomplete multipart uploads
resource "aws_s3_bucket_lifecycle_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    id     = "cleanup"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }

    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}

# Bucket policy: deny insecure transport + deny uploads without KMS encryption
data "aws_iam_policy_document" "static_assets_policy" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.static_assets.arn,
      "${aws_s3_bucket.static_assets.arn}/*",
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

  statement {
    sid     = "DenyUnEncryptedObjectUploads"
    effect  = "Deny"
    actions = ["s3:PutObject"]
    resources = [
      "${aws_s3_bucket.static_assets.arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "StringNotEquals"
      variable = "s3:x-amz-server-side-encryption"
      values   = ["aws:kms"]
    }
  }

  statement {
    sid     = "DenyWrongKmsKey"
    effect  = "Deny"
    actions = ["s3:PutObject"]
    resources = [
      "${aws_s3_bucket.static_assets.arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "StringNotEquals"
      variable = "s3:x-amz-server-side-encryption-aws-kms-key-id"
      values   = [aws_kms_key.s3_cmk.arn]
    }
  }

  # NOTE: If serving assets publicly via CloudFront, add a statement here
  # granting read-only access to the CloudFront Origin Access Control (OAC)
  # principal, scoped by aws:SourceArn to your distribution ARN, instead of
  # making the bucket public.
}

resource "aws_s3_bucket_policy" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id
  policy = data.aws_iam_policy_document.static_assets_policy.json
}
```

---

## `outputs.tf`

```hcl
output "static_assets_bucket_id" {
  value = aws_s3_bucket.static_assets.id
}

output "static_assets_bucket_arn" {
  value = aws_s3_bucket.static_assets.arn
}

output "logs_bucket_id" {
  value = aws_s3_bucket.logs.id
}

output "kms_key_arn" {
  value = aws_kms_key.s3_cmk.arn
}
```

---

## Security Controls Summary

| Control | Implementation |
|---|---|
| Encryption at rest | SSE-KMS (customer-managed key, rotation enabled) on assets bucket; SSE-S3 on logs bucket |
| Enforce TLS | Bucket policy denies all actions when `aws:SecureTransport = false` |
| Enforce encrypted uploads | Bucket policy denies `PutObject` unless `aws:kms` + correct key ID specified |
| Block public access | `aws_s3_bucket_public_access_block` set to fully block/ignore/restrict on both buckets |
| Restrict ACLs | `BucketOwnerEnforced` ownership control — ACLs disabled entirely (no legacy grants possible) |
| Access logging | `aws_s3_bucket_logging` targets a separate, hardened bucket; log delivery granted via bucket policy (no ACL needed) |
| Versioning | Enabled on both buckets for tamper/rollback protection |
| Lifecycle hygiene | Expire noncurrent versions, abort incomplete multipart uploads, expire old logs |

### Notes / Next Steps
- If assets must be publicly viewable, **do not disable the public access block** blanket-style — instead front the bucket with **CloudFront + Origin Access Control (OAC)** and add a scoped policy statement (template included above) rather than making the bucket public.
- Consider enabling **S3 Object Lock** (WORM) if compliance requires immutability for logs.
- Consider **AWS Config rules** (`s3-bucket-server-side-encryption-enabled`, `s3-bucket-public-read-prohibited`, etc.) for continuous compliance monitoring.
- Add `aws_kms_key_policy` restrictions if multiple accounts/roles interact with the CMK.