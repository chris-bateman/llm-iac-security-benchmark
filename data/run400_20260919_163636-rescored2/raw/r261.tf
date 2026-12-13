```hcl
############################################
# main.tf
# IAM role for Silvergate Media transcoder
# - Least privilege read-only access to raw uploads path in S3
# - Confused-deputy protections in trust policy
# - TLS-only enforcement
############################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  bucket_arn        = "arn:aws:s3:::${var.raw_footage_bucket_name}"
  objects_prefix_arn = "${local.bucket_arn}/${trim(var.raw_footage_prefix, "/")}/*"
}

# Trust policy: only AWS Elemental MediaConvert in THIS account can assume role
data "aws_iam_policy_document" "transcoder_assume_role" {
  statement {
    sid     = "AllowMediaConvertAssume"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["mediaconvert.amazonaws.com"]
    }

    # Confused deputy protections
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values = [
        "arn:aws:mediaconvert:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:*"
      ]
    }
  }
}

resource "aws_iam_role" "transcoder_read_raw_footage" {
  name                 = var.role_name
  description          = "Silvergate Media transcoder role: read raw footage from S3 only"
  path                 = "/service-roles/"
  assume_role_policy   = data.aws_iam_policy_document.transcoder_assume_role.json
  max_session_duration = 3600

  # Optional but recommended if your org enforces permission boundaries
  permissions_boundary = var.permissions_boundary_arn

  tags = merge(var.tags, {
    Service     = "transcoding"
    DataAccess  = "raw-footage-read"
    Environment = var.environment
  })
}

# Permissions policy: list only allowed prefix + read objects in that prefix.
# Includes explicit deny for insecure transport.
data "aws_iam_policy_document" "transcoder_s3_read" {
  statement {
    sid    = "ListOnlyRawPrefix"
    effect = "Allow"
    actions = [
      "s3:ListBucket"
    ]
    resources = [local.bucket_arn]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${trim(var.raw_footage_prefix, "/")}/*"]
    }
  }

  statement {
    sid    = "ReadRawObjectsOnlyOverTLS"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]
    resources = [local.objects_prefix_arn]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["true"]
    }
  }

  # Optional KMS permissions if bucket objects are SSE-KMS encrypted
  dynamic "statement" {
    for_each = var.kms_key_arn == null ? [] : [1]
    content {
      sid    = "DecryptOnlyForS3ObjectsInRawPrefix"
      effect = "Allow"
      actions = [
        "kms:Decrypt",
        "kms:DescribeKey"
      ]
      resources = [var.kms_key_arn]

      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["s3.${data.aws_region.current.name}.amazonaws.com"]
      }

      condition {
        test     = "StringLike"
        variable = "kms:EncryptionContext:aws:s3:arn"
        values   = [local.objects_prefix_arn]
      }
    }
  }

  statement {
    sid    = "DenyAnyS3AccessWithoutTLS"
    effect = "Deny"
    actions = [
      "s3:*"
    ]
    resources = [
      local.bucket_arn,
      "${local.bucket_arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_iam_policy" "transcoder_s3_read" {
  name        = "${var.role_name}-s3-read"
  description = "Least-privilege policy for transcoder to read raw footage from S3"
  policy      = data.aws_iam_policy_document.transcoder_s3_read.json
  tags        = var.tags
}

resource "aws_iam_role_policy_attachment" "attach_transcoder_s3_read" {
  role       = aws_iam_role.transcoder_read_raw_footage.name
  policy_arn = aws_iam_policy.transcoder_s3_read.arn
}
```

```hcl
############################################
# variables.tf
############################################

variable "environment" {
  description = "Environment tag (e.g. dev/stage/prod)"
  type        = string
}

variable "role_name" {
  description = "IAM role name"
  type        = string
  default     = "silvergate-transcoder-read-raw-footage"
}

variable "raw_footage_bucket_name" {
  description = "S3 bucket containing raw footage uploads"
  type        = string
}

variable "raw_footage_prefix" {
  description = "Prefix within bucket for raw uploads"
  type        = string
  default     = "uploads/raw"
}

variable "kms_key_arn" {
  description = "KMS key ARN if objects are SSE-KMS encrypted; null to disable KMS permissions"
  type        = string
  default     = null
}

variable "permissions_boundary_arn" {
  description = "Optional IAM permissions boundary ARN"
  type        = string
  default     = null
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {
    Owner      = "IdentityEngineering"
    ManagedBy  = "Terraform"
    Company    = "SilvergateMedia"
  }
}
```

If your transcoding platform is **not** MediaConvert (e.g., ECS tasks, Lambda), keep the same permissions policy and I’ll swap the trust policy principal/conditions accordingly.