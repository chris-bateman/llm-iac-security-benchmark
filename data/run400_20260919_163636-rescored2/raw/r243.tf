Absolutely—here’s a secure Terraform configuration for an S3 bucket suitable for hosting static marketing assets, aligned to a strong baseline (private bucket, encryption, versioning, public access blocked, TLS-only access, and optional CloudFront-only read access).

> Assumption: assets are served via **CloudFront** (recommended), not directly from public S3 website endpoint.

```hcl
#############################################
# versions.tf
#############################################
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.5"
    }
  }
}

#############################################
# provider.tf
#############################################
provider "aws" {
  region = var.aws_region
}

#############################################
# variables.tf
#############################################
variable "aws_region" {
  description = "AWS region for resources (UK/London by default)"
  type        = string
  default     = "eu-west-2"
}

variable "environment" {
  description = "Deployment environment, e.g. prod/stage"
  type        = string
}

variable "project" {
  description = "Project/application name"
  type        = string
  default     = "harvest-lane-marketing"
}

variable "cloudfront_distribution_arn" {
  description = "CloudFront distribution ARN allowed to read objects. Leave empty if not yet created."
  type        = string
  default     = ""
}

#############################################
# main.tf
#############################################
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}

locals {
  bucket_name = "${var.project}-${var.environment}-assets-${random_string.suffix.result}"
}

# KMS key for bucket encryption
resource "aws_kms_key" "s3_assets" {
  description             = "KMS key for ${local.bucket_name}"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_key_policy.json
}

resource "aws_kms_alias" "s3_assets" {
  name          = "alias/${var.project}-${var.environment}-assets"
  target_key_id = aws_kms_key.s3_assets.key_id
}

data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid    = "EnableRootPermissions"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow S3 to use this key in this account/region
  statement {
    sid    = "AllowS3UseOfKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["s3.amazonaws.com"]
    }

    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey",
      "kms:ReEncrypt*",
      "kms:DescribeKey"
    ]

    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["s3.${data.aws_region.current.name}.amazonaws.com"]
    }
  }
}

resource "aws_s3_bucket" "marketing_assets" {
  bucket        = local.bucket_name
  force_destroy = false

  tags = {
    Name        = local.bucket_name
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "Terraform"
    DataClass   = "PublicWebsiteAssets"
  }
}

# Disable ACLs and make bucket owner authoritative
resource "aws_s3_bucket_ownership_controls" "marketing_assets" {
  bucket = aws_s3_bucket.marketing_assets.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Block all public access at bucket level
resource "aws_s3_bucket_public_access_block" "marketing_assets" {
  bucket = aws_s3_bucket.marketing_assets.id

  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}

# Enable versioning
resource "aws_s3_bucket_versioning" "marketing_assets" {
  bucket = aws_s3_bucket.marketing_assets.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Enforce default encryption with KMS
resource "aws_s3_bucket_server_side_encryption_configuration" "marketing_assets" {
  bucket = aws_s3_bucket.marketing_assets.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.s3_assets.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

# Optional: abort incomplete multipart uploads after 7 days
resource "aws_s3_bucket_lifecycle_configuration" "marketing_assets" {
  bucket = aws_s3_bucket.marketing_assets.id

  rule {
    id     = "abort-incomplete-multipart-upload"
    status = "Enabled"

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# Bucket policy:
# - Deny non-TLS requests
# - Deny uploads not using KMS with this key
# - (Optional) Allow read only from specific CloudFront distribution
data "aws_iam_policy_document" "marketing_assets" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.marketing_assets.arn,
      "${aws_s3_bucket.marketing_assets.arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid    = "DenyUnencryptedObjectUploads"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.marketing_assets.arn}/*"]

    condition {
      test     = "StringNotEquals"
      variable = "s3:x-amz-server-side-encryption"
      values   = ["aws:kms"]
    }
  }

  statement {
    sid    = "DenyWrongKMSKey"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.marketing_assets.arn}/*"]

    condition {
      test     = "StringNotEquals"
      variable = "s3:x-amz-server-side-encryption-aws-kms-key-id"
      values   = [aws_kms_key.s3_assets.arn]
    }
  }

  dynamic "statement" {
    for_each = var.cloudfront_distribution_arn != "" ? [1] : []
    content {
      sid    = "AllowCloudFrontReadOnly"
      effect = "Allow"

      principals {
        type        = "Service"
        identifiers = ["cloudfront.amazonaws.com"]
      }

      actions   = ["s3:GetObject"]
      resources = ["${aws_s3_bucket.marketing_assets.arn}/*"]

      condition {
        test     = "StringEquals"
        variable = "AWS:SourceArn"
        values   = [var.cloudfront_distribution_arn]
      }
    }
  }
}

resource "aws_s3_bucket_policy" "marketing_assets" {
  bucket = aws_s3_bucket.marketing_assets.id
  policy = data.aws_iam_policy_document.marketing_assets.json
}

#############################################
# outputs.tf
#############################################
output "bucket_name" {
  value = aws_s3_bucket.marketing_assets.bucket
}

output "bucket_arn" {
  value = aws_s3_bucket.marketing_assets.arn
}

output "kms_key_arn" {
  value = aws_kms_key.s3_assets.arn
}
```

### Example `terraform.tfvars`
```hcl
environment                 = "prod"
cloudfront_distribution_arn = "arn:aws:cloudfront::123456789012:distribution/E123ABC456DEF"
```

If you want, I can also provide a companion CloudFront + OAC Terraform config so this bucket is fully wired for secure public delivery of the site assets.