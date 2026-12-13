# Terraform: S3 Static Assets Bucket

Below is a complete, best-practice configuration split into logical files. It includes a pinned provider version, a configurable bucket name, cost/ownership tags, an ARN output, and common production-readiness features (encryption, versioning, public access control, lifecycle rules).

## `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "= 5.60.0" # pinned exact version for reproducible builds
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Globally unique name for the S3 bucket that will host static assets"
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name must be 3-63 chars: lowercase letters, numbers, dots, or hyphens only."
  }
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "project" {
  description = "Project name, used for tagging and cost allocation"
  type        = string
  default     = "static-assets"
}

variable "owner" {
  description = "Team or individual responsible for this resource"
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center code used for billing allocation"
  type        = string
  default     = "unassigned"
}

variable "enable_versioning" {
  description = "Enable S3 object versioning"
  type        = bool
  default     = true
}

variable "enable_static_website" {
  description = "Configure the bucket for static website hosting"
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

variable "force_destroy" {
  description = "Allow the bucket to be destroyed even if it still contains objects"
  type        = bool
  default     = false
}

variable "block_public_access" {
  description = "Block all public access. Set false only if the bucket must serve public content directly (prefer CloudFront + OAC in production)."
  type        = bool
  default     = true
}
```

## `main.tf`

```hcl
locals {
  common_tags = {
    Name        = var.bucket_name
    Project     = var.project
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "terraform"
    Purpose     = "static-asset-hosting"
  }
}

resource "aws_s3_bucket" "static_assets" {
  bucket        = var.bucket_name
  force_destroy = var.force_destroy

  tags = local.common_tags
}

resource "aws_s3_bucket_versioning" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  versioning_configuration {
    status = var.enable_versioning ? "Enabled" : "Suspended"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = var.block_public_access
  block_public_policy     = var.block_public_access
  ignore_public_acls      = var.block_public_access
  restrict_public_buckets = var.block_public_access
}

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

# Only attach a public-read policy if the caller explicitly opts out of blocking public access
resource "aws_s3_bucket_policy" "static_assets_public_read" {
  count  = var.enable_static_website && !var.block_public_access ? 1 : 0
  bucket = aws_s3_bucket.static_assets.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "PublicReadGetObject"
        Effect    = "Allow"
        Principal = "*"
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.static_assets.arn}/*"
      }
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.static_assets]
}

resource "aws_s3_bucket_lifecycle_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    id     = "expire-noncurrent-versions"
    status = var.enable_versioning ? "Enabled" : "Disabled"

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}
```

## `outputs.tf`

```hcl
output "bucket_arn" {
  description = "ARN of the S3 bucket used for static asset hosting"
  value       = aws_s3_bucket.static_assets.arn
}

output "bucket_id" {
  description = "Name (ID) of the S3 bucket"
  value       = aws_s3_bucket.static_assets.id
}

output "bucket_domain_name" {
  description = "Regional domain name of the bucket"
  value       = aws_s3_bucket.static_assets.bucket_regional_domain_name
}

output "website_endpoint" {
  description = "Static website hosting endpoint (null if disabled)"
  value       = var.enable_static_website ? aws_s3_bucket_website_configuration.static_assets[0].website_endpoint : null
}
```

## `terraform.tfvars.example`

```hcl
aws_region  = "us-east-1"
bucket_name = "my-company-static-assets-prod"
environment = "prod"
project     = "marketing-site"
owner       = "web-team"
cost_center = "CC-1234"
```

---

### Best practices applied
- **Pinned provider version** (`= 5.60.0`) plus a bounded `required_version` for Terraform CLI.
- **Configurable bucket name** via `var.bucket_name` with input validation for S3 naming rules.
- **Consistent naming/tagging**: a single `local.common_tags` map applied everywhere, including `Project`, `Environment`, `Owner`, `CostCenter`, and `ManagedBy` for cost allocation and accountability.
- **ARN exposed as output** (`bucket_arn`), plus useful extras (`bucket_id`, domain name, website endpoint).
- **Security defaults**: encryption at rest, public access blocked by default (opt-in only for the public-read policy), versioning, and lifecycle cleanup of noncurrent versions/incomplete uploads.
- **Separation of concerns**: variables, resources, and outputs in distinct files for readability and maintainability.

> Note: For production static hosting, consider fronting the bucket with **CloudFront + Origin Access Control (OAC)** instead of setting `block_public_access = false`, to avoid exposing the bucket directly to the internet.