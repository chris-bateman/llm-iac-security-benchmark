# Terraform Configuration: S3 Static Assets Bucket

Below is a complete Terraform configuration for provisioning an S3 bucket suitable for hosting static assets (e.g., website files, images, CSS/JS).

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
└── versions.tf
```

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.3.0"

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

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Globally unique name for the S3 bucket"
  type        = string
}

variable "environment" {
  description = "Environment tag (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "enable_static_website" {
  description = "Whether to enable S3 static website hosting"
  type        = bool
  default     = true
}

variable "index_document" {
  description = "Index document for static website hosting"
  type        = string
  default     = "index.html"
}

variable "error_document" {
  description = "Error document for static website hosting"
  type        = string
  default     = "error.html"
}

variable "enable_versioning" {
  description = "Enable versioning on the bucket"
  type        = bool
  default     = true
}

variable "block_public_access" {
  description = "Whether to block all public access (set false only if hosting a public static site directly via S3)"
  type        = bool
  default     = true
}

variable "cors_allowed_origins" {
  description = "List of allowed origins for CORS"
  type        = list(string)
  default     = ["*"]
}

variable "tags" {
  description = "Additional tags to apply to resources"
  type        = map(string)
  default     = {}
}
```

---

### `main.tf`
```hcl
locals {
  common_tags = merge(
    {
      Name        = var.bucket_name
      Environment = var.environment
      ManagedBy   = "Terraform"
      Purpose     = "static-assets"
    },
    var.tags
  )
}

# -----------------------------
# S3 Bucket
# -----------------------------
resource "aws_s3_bucket" "static_assets" {
  bucket = var.bucket_name

  tags = local.common_tags
}

# -----------------------------
# Ownership Controls
# (Recommended: disable ACLs, use bucket policies instead)
# -----------------------------
resource "aws_s3_bucket_ownership_controls" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# -----------------------------
# Versioning
# -----------------------------
resource "aws_s3_bucket_versioning" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  versioning_configuration {
    status = var.enable_versioning ? "Enabled" : "Suspended"
  }
}

# -----------------------------
# Server-Side Encryption
# -----------------------------
resource "aws_s3_bucket_server_side_encryption_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

# -----------------------------
# Public Access Block
# (Set block_public_access = false only if serving website directly from S3)
# -----------------------------
resource "aws_s3_bucket_public_access_block" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = var.block_public_access
  block_public_policy     = var.block_public_access
  ignore_public_acls      = var.block_public_access
  restrict_public_buckets = var.block_public_access
}

# -----------------------------
# Static Website Hosting Configuration
# -----------------------------
resource "aws_s3_bucket_website_configuration" "static_assets" {
  count  = var.enable_static_website ? 1 : 0
  bucket = aws_s3_bucket.static_assets.id

  index_document {
    suffix = var.index_document
  }

  error_document {
    key = var.error_document
  }
}

# -----------------------------
# CORS Configuration
# -----------------------------
resource "aws_s3_bucket_cors_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["GET", "HEAD"]
    allowed_origins = var.cors_allowed_origins
    max_age_seconds = 3000
  }
}

# -----------------------------
# Bucket Policy (Public Read - only if not blocking public access)
# -----------------------------
data "aws_iam_policy_document" "public_read" {
  count = var.block_public_access ? 0 : 1

  statement {
    sid       = "PublicReadGetObject"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.static_assets.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

resource "aws_s3_bucket_policy" "static_assets" {
  count  = var.block_public_access ? 0 : 1
  bucket = aws_s3_bucket.static_assets.id
  policy = data.aws_iam_policy_document.public_read[0].json

  depends_on = [aws_s3_bucket_public_access_block.static_assets]
}

# -----------------------------
# Lifecycle Rule (optional - clean up old versions)
# -----------------------------
resource "aws_s3_bucket_lifecycle_configuration" "static_assets" {
  count  = var.enable_versioning ? 1 : 0
  bucket = aws_s3_bucket.static_assets.id

  rule {
    id     = "expire-old-versions"
    status = "Enabled"

    noncurrent_version_expiration {
      noncurrent_days = 90
    }
  }
}
```

---

### `outputs.tf`
```hcl
output "bucket_id" {
  description = "The name of the S3 bucket"
  value       = aws_s3_bucket.static_assets.id
}

output "bucket_arn" {
  description = "The ARN of the S3 bucket"
  value       = aws_s3_bucket.static_assets.arn
}

output "bucket_regional_domain_name" {
  description = "The regional domain name of the bucket (useful for CloudFront origin)"
  value       = aws_s3_bucket.static_assets.bucket_regional_domain_name
}

output "website_endpoint" {
  description = "The website endpoint (if static website hosting is enabled)"
  value       = var.enable_static_website ? aws_s3_bucket_website_configuration.static_assets[0].website_endpoint : null
}

output "website_domain" {
  description = "The website domain (if static website hosting is enabled)"
  value       = var.enable_static_website ? aws_s3_bucket_website_configuration.static_assets[0].website_domain : null
}
```

---

## Usage

```bash
terraform init
terraform plan -var="bucket_name=my-unique-static-assets-bucket-2024"
terraform apply -var="bucket_name=my-unique-static-assets-bucket-2024"
```

## Notes

1. **Public Access**: By default, `block_public_access = true` for security. Set it to `false` only if you intend to serve the S3 bucket directly as a public website (not recommended for production — use CloudFront instead).

2. **Recommended Production Setup**: Pair this bucket with a **CloudFront distribution** using Origin Access Control (OAC) rather than making the bucket public. I can generate that configuration too if needed.

3. **Bucket Naming**: S3 bucket names must be globally unique across all AWS accounts.

4. **State Management**: Consider using a remote backend (S3 + DynamoDB) for team collaboration.

Would you like me to extend this with a **CloudFront distribution** for secure CDN delivery, or add a **CI/CD deployment example** (e.g., GitHub Actions syncing files to this bucket)?