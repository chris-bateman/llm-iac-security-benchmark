# Terraform: S3 + CloudFront with Origin Access Identity

Below is a complete, production-ready Terraform configuration that serves a private S3 bucket through CloudFront using a legacy Origin Access Identity (OAI). It follows common best practices: consistent naming via `locals`, cost-allocation tags, a parameterised default root object, and useful outputs.

## File structure

```
.
├── versions.tf
├── variables.tf
├── main.tf
├── outputs.tf
```

---

### `versions.tf`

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

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Short project name used as a prefix for all resource names."
  type        = string
  default     = "static-site"
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
  default     = "prod"
}

variable "cost_center" {
  description = "Cost center / billing code used for chargeback tagging."
  type        = string
  default     = "unassigned"
}

variable "owner" {
  description = "Team or individual responsible for this infrastructure."
  type        = string
  default     = "platform-team"
}

variable "default_root_object" {
  description = "Object CloudFront returns when a viewer requests the root URL."
  type        = string
  default     = "index.html"
}

variable "price_class" {
  description = "CloudFront price class controlling edge location coverage."
  type        = string
  default     = "PriceClass_100"

  validation {
    condition     = contains(["PriceClass_100", "PriceClass_200", "PriceClass_All"], var.price_class)
    error_message = "price_class must be one of PriceClass_100, PriceClass_200, or PriceClass_All."
  }
}

variable "enable_versioning" {
  description = "Whether to enable S3 bucket versioning."
  type        = bool
  default     = true
}

variable "extra_tags" {
  description = "Additional tags to merge into every resource."
  type        = map(string)
  default     = {}
}
```

---

### `main.tf`

```hcl
locals {
  # Consistent naming convention: <project>-<environment>-<purpose>
  name_prefix = "${var.project_name}-${var.environment}"

  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "terraform"
    },
    var.extra_tags
  )
}

# ---------------------------------------------------------------------------
# S3 bucket (origin) - private, encrypted, versioned
# ---------------------------------------------------------------------------

resource "aws_s3_bucket" "origin" {
  bucket = "${local.name_prefix}-origin"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-origin"
  })
}

resource "aws_s3_bucket_public_access_block" "origin" {
  bucket = aws_s3_bucket.origin.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "origin" {
  bucket = aws_s3_bucket.origin.id

  versioning_configuration {
    status = var.enable_versioning ? "Enabled" : "Suspended"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "origin" {
  bucket = aws_s3_bucket.origin.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# ---------------------------------------------------------------------------
# CloudFront Origin Access Identity
# ---------------------------------------------------------------------------

resource "aws_cloudfront_origin_access_identity" "this" {
  comment = "OAI for ${local.name_prefix} CloudFront distribution"
}

# ---------------------------------------------------------------------------
# S3 bucket policy - allow only the CloudFront OAI to read objects
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "origin_access" {
  statement {
    sid    = "AllowCloudFrontOAIRead"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.this.iam_arn]
    }

    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.origin.arn}/*"]
  }
}

resource "aws_s3_bucket_policy" "origin" {
  bucket = aws_s3_bucket.origin.id
  policy = data.aws_iam_policy_document.origin_access.json
}

# ---------------------------------------------------------------------------
# CloudFront distribution
# ---------------------------------------------------------------------------

resource "aws_cloudfront_distribution" "this" {
  comment             = "${local.name_prefix} distribution"
  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = var.default_root_object
  price_class         = var.price_class

  origin {
    domain_name = aws_s3_bucket.origin.bucket_regional_domain_name
    origin_id   = "${local.name_prefix}-s3-origin"

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.this.cloudfront_access_identity_path
    }
  }

  default_cache_behavior {
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = "${local.name_prefix}-s3-origin"
    viewer_protocol_policy = "redirect-to-https"
    compress               = true

    forwarded_values {
      query_string = false

      cookies {
        forward = "none"
      }
    }

    min_ttl     = 0
    default_ttl = 3600
    max_ttl     = 86400
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-cdn"
  })
}
```

---

### `outputs.tf`

```hcl
output "s3_bucket_name" {
  description = "Name of the S3 origin bucket."
  value       = aws_s3_bucket.origin.bucket
}

output "s3_bucket_arn" {
  description = "ARN of the S3 origin bucket."
  value       = aws_s3_bucket.origin.arn
}

output "cloudfront_distribution_id" {
  description = "ID of the CloudFront distribution."
  value       = aws_cloudfront_distribution.this.id
}

output "cloudfront_distribution_domain_name" {
  description = "Domain name of the CloudFront distribution, used to access the site."
  value       = aws_cloudfront_distribution.this.domain_name
}

output "cloudfront_origin_access_identity_arn" {
  description = "IAM ARN of the Origin Access Identity granted read access to the bucket."
  value       = aws_cloudfront_origin_access_identity.this.iam_arn
}
```

---

## Notes on best practices applied

- **Consistent naming** — `local.name_prefix` (`<project>-<environment>`) is used everywhere so resources are easy to identify and grep across environments.
- **Cost-allocation tags** — every taggable resource gets `Project`, `Environment`, `Owner`, `CostCenter`, and `ManagedBy`, merged with any `extra_tags` supplied by the caller.
- **Parameterised root object** — `var.default_root_object` (defaults to `index.html`) is wired into `default_root_object` on the distribution, so it can be overridden per environment without editing code.
- **Least privilege** — the bucket blocks all public access; only the CloudFront OAI principal can `GetObject`, enforced via an `aws_iam_policy_document` bucket policy.
- **Security defaults** — server-side encryption, versioning (toggleable), HTTPS-only viewer policy (`redirect-to-https`).
- **Useful outputs** — bucket identifiers, distribution ID, OAI ARN, and critically the **CloudFront domain name** for DNS/CNAME setup or smoke testing.

### Suggested improvements for production
- Add a custom domain via `aliases` + `aws_acm_certificate` (must be in `us-east-1`) instead of `cloudfront_default_certificate`.
- Consider replacing OAI with **Origin Access Control (OAC)** — AWS's newer, recommended mechanism (`aws_cloudfront_origin_access_control`), since OAI is in maintenance mode.
- Add `aws_cloudfront_distribution` logging config and a WAF association if needed.
- Store Terraform state remotely (S3 backend + DynamoDB lock table) for team use.