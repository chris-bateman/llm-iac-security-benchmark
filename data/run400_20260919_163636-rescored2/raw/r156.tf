Here is a complete Terraform configuration that provisions a private S3 bucket served through an Amazon CloudFront distribution using an **Origin Access Identity (OAI)**.

The configuration follows standard AWS and Terraform best practices, including consistent naming conventions, tags for cost tracking, input parameterization, and output definitions.

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "The AWS region where resources will be deployed."
  default     = "us-east-1"
}

variable "project_name" {
  type        = string
  description = "Name of the project used for naming and cost-allocation tags."
  default     = "web-app"
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, staging, prod)."
  default     = "prod"
}

variable "default_root_object" {
  type        = string
  description = "The default object requested from the root URL (e.g., index.html)."
  default     = "index.html"
}
```

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# Local variables for consistent resource naming and tagging
locals {
  name_prefix  = "${var.project_name}-${var.environment}"
  s3_origin_id = "S3-${local.name_prefix}"

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

# ------------------------------------------------------------------------------
# S3 Bucket Setup (Private Access Only)
# ------------------------------------------------------------------------------

# Random string suffix to guarantee globally unique S3 bucket name
resource "random_string" "suffix" {
  length  = 8
  special = false
  upper   = false
}

resource "aws_s3_bucket" "cdn_bucket" {
  bucket        = "${local.name_prefix}-${random_string.suffix.result}"
  force_destroy = true

  tags = local.common_tags
}

# Block all public network access to the S3 bucket
resource "aws_s3_bucket_public_access_block" "cdn_bucket_public_block" {
  bucket = aws_s3_bucket.cdn_bucket.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ------------------------------------------------------------------------------
# CloudFront & OAI Setup
# ------------------------------------------------------------------------------

# Create Origin Access Identity
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for accessing ${local.name_prefix} S3 bucket"
}

# IAM Policy document allowing OAI to read S3 objects
data "aws_iam_policy_document" "s3_policy" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.cdn_bucket.arn}/*"]

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.oai.iam_arn]
    }
  }
}

# Attach IAM policy to S3 bucket
resource "aws_s3_bucket_policy" "cdn_bucket_policy" {
  bucket = aws_s3_bucket.cdn_bucket.id
  policy = data.aws_iam_policy_document.s3_policy.json
}

# CloudFront Distribution
resource "aws_cloudfront_distribution" "s3_distribution" {
  origin {
    domain_name = aws_s3_bucket.cdn_bucket.bucket_regional_domain_name
    origin_id   = local.s3_origin_id

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  enabled             = true
  is_ipv6_enabled     = true
  comment             = "CloudFront distribution for ${local.name_prefix}"
  default_root_object = var.default_root_object

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = local.s3_origin_id

    forwarded_values {
      query_string = false

      cookies {
        forward = "none"
      }
    }

    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 0
    default_ttl            = 3600
    max_ttl                = 86400
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  tags = local.common_tags
}
```

---

### `outputs.tf`

```hcl
output "cloudfront_distribution_domain_name" {
  description = "The domain name corresponding to the CloudFront distribution."
  value       = aws_cloudfront_distribution.s3_distribution.domain_name
}

output "cloudfront_distribution_id" {
  description = "The ID of the CloudFront distribution."
  value       = aws_cloudfront_distribution.s3_distribution.id
}

output "s3_bucket_name" {
  description = "The name of the backend S3 bucket."
  value       = aws_s3_bucket.cdn_bucket.id
}
```

---

### Key Features Included:
1. **Security**: Public access to the S3 bucket is completely blocked via `aws_s3_bucket_public_access_block`. The bucket is accessible only via CloudFront through the Origin Access Identity (OAI).
2. **Consistency & Flexibility**: Uses `local.name_prefix` to maintain predictable resource naming across environments.
3. **Cost Allocation**: Adds consistent resource tags (`Project`, `Environment`, `ManagedBy`) using the AWS provider standards to simplify cost tracking.
4. **Parameterization**: `default_root_object` is configurable using variable inputs, defaulting to `index.html`.
5. **Outputs**: Exposes the CloudFront distribution domain name along with distribution ID and S3 bucket name.