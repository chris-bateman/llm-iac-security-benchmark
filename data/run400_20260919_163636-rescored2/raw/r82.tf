Here is a production-ready, secure Terraform configuration (compatible with AWS Provider v5+) designed following AWS security best practices.

It provisions two S3 buckets:
1. **Target Asset Bucket**: Configured with strict security constraints.
2. **Access Log Bucket**: A separate dedicated bucket to safely store access logs without relying on legacy S3 ACLs.

---

### Secure S3 Architecture (`main.tf`)

```hcl
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# Identity data source used for policy conditions
data "aws_caller_identity" "current" {}

# Random suffix to ensure unique S3 bucket naming
resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}

# ============================================================================
# 1. ACCESS LOGGING BUCKET SETUP
# ============================================================================

resource "aws_s3_bucket" "logs" {
  bucket        = "${var.bucket_prefix}-access-logs-${random_string.suffix.result}"
  force_destroy = var.force_destroy

  tags = merge(var.tags, {
    Name = "${var.bucket_prefix}-access-logs"
  })
}

# Best Practice: Disable ACLs and rely on Object Ownership
resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Best Practice: Block ALL Public Access to the log bucket
resource "aws_s3_bucket_public_access_block" "logs" {
  bucket = aws_s3_bucket.logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Best Practice: Enable Default Server-Side Encryption (SSE-S3) for log bucket
resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Grant AWS Logging Service permission to write access logs without requiring ACLs
data "aws_iam_policy_document" "logs_bucket_policy" {
  statement {
    sid    = "S3ServerAccessLogDelivery"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logging.s3.amazonaws.com"]
    }

    actions = [
      "s3:PutObject"
    ]

    resources = [
      "${aws_s3_bucket.logs.arn}/*"
    ]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  statement {
    sid    = "EnforceTLSRequestsOnly"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]

    resources = [
      aws_s3_bucket.logs.arn,
      "${aws_s3_bucket.logs.arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id
  policy = data.aws_iam_policy_document.logs_bucket_policy.json
}

# ============================================================================
# 2. STATIC ASSETS BUCKET SETUP
# ============================================================================

resource "aws_s3_bucket" "assets" {
  bucket        = "${var.bucket_prefix}-static-assets-${random_string.suffix.result}"
  force_destroy = var.force_destroy

  tags = merge(var.tags, {
    Name = "${var.bucket_prefix}-static-assets"
  })
}

# Best Practice: Restrict Bucket ACLs by enforcing Bucket Owner Ownership
resource "aws_s3_bucket_ownership_controls" "assets" {
  bucket = aws_s3_bucket.assets.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Best Practice: Enable Versioning for Asset Recovery & Integrity
resource "aws_s3_bucket_versioning" "assets" {
  bucket = aws_s3_bucket.assets.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Best Practice: Block ALL Public Access (Access should be routed via CloudFront or OAC)
resource "aws_s3_bucket_public_access_block" "assets" {
  bucket = aws_s3_bucket.assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Best Practice: Enable Server-Side Encryption at Rest (SSE-S3 or SSE-KMS)
resource "aws_s3_bucket_server_side_encryption_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # Use "aws:kms" if using customer managed KMS keys
    }
    bucket_key_enabled = true
  }
}

# Best Practice: Enable Access Logging forwarding to dedicated Log Bucket
resource "aws_s3_bucket_logging" "assets" {
  bucket = aws_s3_bucket.assets.id

  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "s3-access-logs/"
}

# Best Practice: Enforce HTTPS/SSL Only for all requests
data "aws_iam_policy_document" "assets_bucket_policy" {
  statement {
    sid    = "EnforceHTTPSOnly"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = [
      "s3:*"
    ]

    resources = [
      aws_s3_bucket.assets.arn,
      "${aws_s3_bucket.assets.arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "assets" {
  bucket = aws_s3_bucket.assets.id
  policy = data.aws_iam_policy_document.assets_bucket_policy.json

  depends_on = [aws_s3_bucket_public_access_block.assets]
}
```

---

### Input Variables (`variables.tf`)

```hcl
variable "aws_region" {
  type        = string
  description = "The AWS region where resources will be created."
  default     = "us-east-1"
}

variable "bucket_prefix" {
  type        = string
  description = "Prefix used for naming the created S3 buckets."
  default     = "my-company"
}

variable "force_destroy" {
  type        = bool
  description = "A boolean that indicates all objects should be deleted from the bucket so that the bucket can be destroyed without error."
  default     = false
}

variable "tags" {
  type        = map(string)
  description = "A mapping of tags to assign to the resources."
  default = {
    Environment = "production"
    ManagedBy   = "Terraform"
    Security    = "Hardened"
  }
}
```

---

### Outputs (`outputs.tf`)

```hcl
output "assets_bucket_name" {
  description = "Name of the static assets S3 bucket."
  value       = aws_s3_bucket.assets.id
}

output "assets_bucket_arn" {
  description = "ARN of the static assets S3 bucket."
  value       = aws_s3_bucket.assets.arn
}

output "logging_bucket_name" {
  description = "Name of the dedicated access logging S3 bucket."
  value       = aws_s3_bucket.logs.id
}
```

---

### Summary of Applied Security Controls

1. **Access Control Lists (ACLs) Disabled**: Configured `object_ownership = "BucketOwnerEnforced"`. This disables AWS ACLs completely and delegates all access control strictly to IAM policies and S3 Bucket Policies (AWS modern recommendation).
2. **Public Access Blocked**: Enabled all four flags (`block_public_acls`, `block_public_policy`, `ignore_public_acls`, `restrict_public_buckets`) on both asset and logging buckets.
3. **Transport Security (Enforce SSL)**: Bucket policy contains an explicit `Deny` statement triggering on requests where `"aws:SecureTransport": "false"`.
4. **Encryption at Rest**: SSE-S3 (`AES256`) is applied with `bucket_key_enabled = true` to lower request/KMS costs while enforcing data-at-rest encryption.
5. **Access Logging Enabled**: Configured target logging to write server access logs into a secondary isolated bucket using modern, service-principal policy permissions (`logging.s3.amazonaws.com`).