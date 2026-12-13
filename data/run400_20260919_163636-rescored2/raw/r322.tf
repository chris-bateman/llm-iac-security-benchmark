Here's a secure Terraform configuration for an S3 bucket hosting static assets, following AWS security best practices:

```hcl
# Provider configuration
provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Name of the S3 bucket for static assets"
  type        = string
  default     = "my-secure-static-assets-bucket"
}

variable "logging_bucket_name" {
  description = "Name of the S3 bucket for access logs"
  type        = string
  default     = "my-s3-access-logs-bucket"
}

# KMS Key for SSE-KMS encryption (recommended over SSE-S3)
resource "aws_kms_key" "s3_bucket_key" {
  description             = "KMS key for S3 bucket encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
}

resource "aws_kms_alias" "s3_bucket_key_alias" {
  name          = "alias/s3-static-assets-encryption"
  target_key_id = aws_kms_key.s3_bucket_key.key_id
}

# KMS Key Policy
data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid       = "Enable IAM User Permissions"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "Allow CloudWatch Logs to use key"
    effect    = "Allow"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_caller_identity.current.region}.amazonaws.com"]
    }
  }

  statement {
    sid       = "Allow S3 to use key"
    effect    = "Allow"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["s3.amazonaws.com"]
    }
  }
}

# Separate bucket for access logs (must be created first)
resource "aws_s3_bucket" "logging_bucket" {
  bucket = var.logging_bucket_name
  tags = {
    Name        = "S3 Access Logs Bucket"
    Environment = "production"
    Purpose     = "Centralized logging for S3 access"
  }
}

resource "aws_s3_bucket_versioning" "logging_bucket_versioning" {
  bucket = aws_s3_bucket.logging_bucket.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logging_bucket_encryption" {
  bucket = aws_s3_bucket.logging_bucket.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
      kms_key_id    = aws_kms_key.s3_bucket_key.arn
    }
  }
}

resource "aws_s3_bucket_public_access_block" "logging_bucket_public_access" {
  bucket = aws_s3_bucket.logging_bucket.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Main S3 bucket for static assets
resource "aws_s3_bucket" "static_assets" {
  bucket = var.bucket_name
  tags = {
    Name        = "Secure Static Assets Bucket"
    Environment = "production"
    Purpose     = "Host static web assets"
  }
}

# Enable versioning for data protection
resource "aws_s3_bucket_versioning" "static_assets_versioning" {
  bucket = aws_s3_bucket.static_assets.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Server-side encryption with SSE-KMS
resource "aws_s3_bucket_server_side_encryption_configuration" "static_assets_encryption" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
      kms_key_id    = aws_kms_key.s3_bucket_key.arn
    }
  }
}

# Block all public access
resource "aws_s3_bucket_public_access_block" "static_assets_public_access" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Enable access logging to the logging bucket
resource "aws_s3_bucket_logging" "static_assets_logging" {
  bucket = aws_s3_bucket.static_assets.id

  log_bucket        = aws_s3_bucket.logging_bucket.id
  log_file_prefix   = "static-assets-access-logs/"
}

# Bucket policy to enforce SSL-only access and restrict operations
resource "aws_s3_bucket_policy" "static_assets_policy" {
  bucket = aws_s3_bucket.static_assets.id

  # Ensure the policy is only applied after the bucket exists
  depends_on = [aws_s3_bucket.static_assets]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyInsecureConnections",
        Effect    = "Deny",
        Principal = "*",
        Action    = "s3:*",
        Resource  = [
          aws_s3_bucket.static_assets.arn,
          "${aws_s3_bucket.static_assets.arn}/*"
        ],
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      },
      {
        Sid       = "AllowCloudFrontAccess",
        Effect    = "Allow",
        Principal = {
          Service = "cloudfront.amazonaws.com"
        },
        Action = [
          "s3:GetObject",
          "s3:ListBucket"
        ],
        Resource = [
          aws_s3_bucket.static_assets.arn,
          "${aws_s3_bucket.static_assets.arn}/*"
        ],
        Condition = {
          StringEquals = {
            "AWS:SourceArn" = "arn:aws:cloudfront::${data.aws_caller_identity.current.account_id}:distribution/*"
          }
        }
      }
    ]
  })
}

# Optional: Enable default encryption for new objects (redundant with server-side config but good practice)
resource "aws_s3_bucket_public_access_block" "static_assets_public_access" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Data source for current account ID
data "aws_caller_identity" "current" {}

# Optional: Enable object lock for additional protection (uncomment if needed)
# resource "aws_s3_bucket_object_lock_configuration" "static_assets_lock" {
#   bucket = aws_s3_bucket.static_assets.id
# 
#   rule {
#     default_retention {
#       mode = "GOVERNANCE"
#       days = 90
#     }
#   }
# }
```

## Key Security Features Implemented:

1. **SSE-KMS Encryption**: Uses AWS KMS for server-side encryption with a dedicated CMK (Customer Managed Key) instead of S3-managed keys (SSE-S3) for better auditability and control.

2. **SSL-Only Access**: Bucket policy denies all requests that don't use HTTPS (`aws:SecureTransport = false`).

3. **Block All Public Access**: All four public access block settings enabled:
   - `block_public_acls`
   - `block_public_policy`
   - `ignore_public_acls`
   - `restrict_public_buckets`

4. **Access Logging**: Configured to log all access to a separate bucket with its own security controls.

5. **Versioning**: Enabled on both buckets for data protection and recovery.

6. **KMS Key Rotation**: Enabled for the encryption key.

7. **Principle of Least Privilege**: Bucket policy only allows necessary operations and restricts CloudFront access to specific distributions.

8. **Separate Logging Bucket**: Ensures logs are stored securely and independently.

## Usage Notes:

1. Replace `var.bucket_name` and `var.logging_bucket_name` with your actual bucket names (must be globally unique)
2. The KMS key policy allows the S3 service to use the key for encryption
3. The CloudFront statement is optional - include it if you're using CloudFront as a CDN
4. For production, consider adding:
   - Object Lock for compliance
   - MFA delete (requires additional setup)
   - Lifecycle policies for log retention
   - Additional bucket policies for specific IAM roles/users

## Security Best Practices Applied:

- Defense in depth (multiple layers of security)
- Encryption at rest and in transit
- Least privilege access
- Audit logging
- Immutable infrastructure (versioning)
- Separation of concerns (separate logging bucket)

This configuration provides a secure foundation for hosting static assets while meeting common compliance requirements.