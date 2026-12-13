# Private S3 Bucket with CloudFront OAI

Below is a complete Terraform configuration that creates a private S3 bucket accessible only through CloudFront using an Origin Access Identity (OAI).

## `main.tf`

```hcl
terraform {
  required_version = ">= 1.0"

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

# ---------------------------------------------------------------------------
# Random suffix to ensure globally unique bucket name
# ---------------------------------------------------------------------------
resource "random_id" "bucket_suffix" {
  byte_length = 4
}

# ---------------------------------------------------------------------------
# S3 Bucket (private)
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "private_bucket" {
  bucket = "${var.bucket_name_prefix}-${random_id.bucket_suffix.hex}"

  tags = var.tags
}

# Block all public access
resource "aws_s3_bucket_public_access_block" "private_bucket" {
  bucket = aws_s3_bucket.private_bucket.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Enable versioning (optional but recommended)
resource "aws_s3_bucket_versioning" "private_bucket" {
  bucket = aws_s3_bucket.private_bucket.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Server-side encryption
resource "aws_s3_bucket_server_side_encryption_configuration" "private_bucket" {
  bucket = aws_s3_bucket.private_bucket.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# ---------------------------------------------------------------------------
# CloudFront Origin Access Identity
# ---------------------------------------------------------------------------
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for ${aws_s3_bucket.private_bucket.bucket}"
}

# ---------------------------------------------------------------------------
# S3 Bucket Policy — allow only CloudFront OAI to read objects
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "s3_policy" {
  statement {
    sid    = "AllowCloudFrontOAIRead"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.oai.iam_arn]
    }

    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.private_bucket.arn}/*"]
  }

  # Optional: allow OAI to list bucket (needed for some CF behaviors, e.g., custom error pages)
  statement {
    sid    = "AllowCloudFrontOAIList"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.oai.iam_arn]
    }

    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.private_bucket.arn]
  }
}

resource "aws_s3_bucket_policy" "private_bucket_policy" {
  bucket = aws_s3_bucket.private_bucket.id
  policy = data.aws_iam_policy_document.s3_policy.json

  depends_on = [aws_s3_bucket_public_access_block.private_bucket]
}

# ---------------------------------------------------------------------------
# CloudFront Distribution
# ---------------------------------------------------------------------------
resource "aws_cloudfront_distribution" "cdn" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "CDN for ${aws_s3_bucket.private_bucket.bucket}"
  default_root_object = var.default_root_object
  price_class         = var.price_class

  origin {
    domain_name = aws_s3_bucket.private_bucket.bucket_regional_domain_name
    origin_id   = local.s3_origin_id

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  default_cache_behavior {
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = local.s3_origin_id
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

  tags = var.tags
}

locals {
  s3_origin_id = "S3-${aws_s3_bucket.private_bucket.bucket}"
}
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name_prefix" {
  description = "Prefix for the S3 bucket name"
  type        = string
  default     = "private-cdn-bucket"
}

variable "default_root_object" {
  description = "Default root object for CloudFront"
  type        = string
  default     = "index.html"
}

variable "price_class" {
  description = "CloudFront price class"
  type        = string
  default     = "PriceClass_100"
}

variable "tags" {
  description = "Tags to apply to resources"
  type        = map(string)
  default = {
    Project     = "private-s3-cloudfront"
    Environment = "dev"
  }
}
```

## `outputs.tf`

```hcl
output "bucket_name" {
  description = "Name of the private S3 bucket"
  value       = aws_s3_bucket.private_bucket.bucket
}

output "bucket_arn" {
  description = "ARN of the private S3 bucket"
  value       = aws_s3_bucket.private_bucket.arn
}

output "cloudfront_distribution_id" {
  description = "ID of the CloudFront distribution"
  value       = aws_cloudfront_distribution.cdn.id
}

output "cloudfront_domain_name" {
  description = "Domain name of the CloudFront distribution"
  value       = aws_cloudfront_distribution.cdn.domain_name
}

output "cloudfront_url" {
  description = "Full HTTPS URL of the CloudFront distribution"
  value       = "https://${aws_cloudfront_distribution.cdn.domain_name}"
}

output "oai_iam_arn" {
  description = "IAM ARN of the CloudFront Origin Access Identity"
  value       = aws_cloudfront_origin_access_identity.oai.iam_arn
}
```

---

## Notes

1. **OAI vs OAC**: This uses the classic **Origin Access Identity (OAI)**, as requested. AWS now recommends **Origin Access Control (OAC)** for new setups (supports SSE-KMS, better security), but OAI is simpler and still fully supported.

2. **Public Access Block**: The bucket blocks all public access at the account/bucket level — access is only possible via the bucket policy granting the OAI's IAM identity `s3:GetObject`.

3. **Deploying content**: Upload files to the bucket using `aws_s3_object` resources or via CI/CD — they'll be served through CloudFront using paths like `https://<distribution-domain>/index.html`.

4. **Custom domain**: To use a custom domain, add an `aliases` block and `acm_certificate_arn` in `viewer_certificate` (must be in `us-east-1` for CloudFront).

5. **Upgrade to OAC** (optional): If you want the modern approach, replace the OAI resource with `aws_cloudfront_origin_access_control` and update the origin's `origin_access_control_id` instead of `s3_origin_config`. Let me know if you'd like that variant.