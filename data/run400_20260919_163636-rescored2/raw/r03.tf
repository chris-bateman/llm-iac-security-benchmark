# Harvest Lane – Secure S3 Bucket for Static Marketing Assets

Below is a Terraform configuration for an S3 bucket hosting static marketing website assets, aligned with a typical security baseline (encryption at rest, no public ACLs/policies, versioning, logging, TLS-only access, and lifecycle management). Since this bucket serves **static website assets to the public**, public *read* access is delivered via **CloudFront + Origin Access Control (OAC)** rather than a public bucket — this is the current AWS-recommended secure pattern and avoids opening the S3 bucket itself to the internet.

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
  region = "eu-west-2" # London — data residency for UK-based company
}

data "aws_caller_identity" "current" {}

locals {
  bucket_name         = "harvestlane-marketing-assets"
  log_bucket_name     = "harvestlane-marketing-assets-logs"
  common_tags = {
    Project     = "harvest-lane-marketing-site"
    Environment = "production"
    Owner       = "engineering"
    ManagedBy   = "terraform"
  }
}

# ---------------------------------------------------------------------------
# Access log bucket (separate bucket, also locked down)
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "logs" {
  bucket = local.log_bucket_name
  tags   = local.common_tags
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket                  = aws_s3_bucket.logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    id     = "expire-old-logs"
    status = "Enabled"
    expiration {
      days = 365
    }
  }
}

# ---------------------------------------------------------------------------
# Primary asset bucket
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "assets" {
  bucket = local.bucket_name
  tags   = local.common_tags
}

# Disable ACLs entirely; use bucket policy only (modern best practice)
resource "aws_s3_bucket_ownership_controls" "assets" {
  bucket = aws_s3_bucket.assets.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Block ALL public access at the bucket level — access only via CloudFront OAC
resource "aws_s3_bucket_public_access_block" "assets" {
  bucket                  = aws_s3_bucket.assets.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Encryption at rest (SSE-S3; swap for aws:kms + key if a CMK is required)
resource "aws_s3_bucket_server_side_encryption_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

# Versioning — protects against accidental overwrite/deletion, supports rollback
resource "aws_s3_bucket_versioning" "assets" {
  bucket = aws_s3_bucket.assets.id
  versioning_configuration {
    status = "Enabled"
  }
}

# Server access logging
resource "aws_s3_bucket_logging" "assets" {
  bucket        = aws_s3_bucket.assets.id
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "s3-access-logs/"
}

# Lifecycle: clean up noncurrent versions, abort stale multipart uploads
resource "aws_s3_bucket_lifecycle_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id

  rule {
    id     = "cleanup-noncurrent-versions"
    status = "Enabled"

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# CORS — allow the marketing site's own domain(s) to fetch assets if needed
resource "aws_s3_bucket_cors_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id

  cors_rule {
    allowed_methods = ["GET", "HEAD"]
    allowed_origins = ["https://www.harvestlane.co.uk"]
    allowed_headers = ["*"]
    max_age_seconds = 3600
  }
}

# ---------------------------------------------------------------------------
# CloudFront Origin Access Control (secure public delivery path)
# ---------------------------------------------------------------------------
resource "aws_cloudfront_origin_access_control" "assets" {
  name                              = "harvestlane-assets-oac"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "assets" {
  enabled             = true
  default_root_object = "index.html"
  comment             = "Harvest Lane marketing static assets"

  origin {
    domain_name              = aws_s3_bucket.assets.bucket_regional_domain_name
    origin_id                = "s3-harvestlane-assets"
    origin_access_control_id = aws_cloudfront_origin_access_control.assets.id
  }

  default_cache_behavior {
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = "s3-harvestlane-assets"
    viewer_protocol_policy = "redirect-to-https"

    forwarded_values {
      query_string = false
      cookies {
        forward = "none"
      }
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
    # For production, replace with an ACM cert + minimum_protocol_version:
    # acm_certificate_arn      = aws_acm_certificate.site.arn
    # ssl_support_method       = "sni-only"
    # minimum_protocol_version = "TLSv1.2_2021"
  }

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# Bucket policy: allow only CloudFront (via OAC) and enforce TLS
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "assets" {
  statement {
    sid    = "AllowCloudFrontServicePrincipalRead"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.assets.arn}/*"]

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.assets.arn]
    }
  }

  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions   = ["s3:*"]
    resources = [
      aws_s3_bucket.assets.arn,
      "${aws_s3_bucket.assets.arn}/*",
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
  policy = data.aws_iam_policy_document.assets.json
}

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------
output "bucket_name" {
  value = aws_s3_bucket.assets.id
}

output "cloudfront_domain_name" {
  value = aws_cloudfront_distribution.assets.domain_name
}
```

## Security baseline checklist covered

| Control | Implementation |
|---|---|
| No public bucket/object ACLs | `BucketOwnerEnforced` ownership + Public Access Block fully enabled |
| No public bucket policy | Access restricted to CloudFront OAC via `SourceArn` condition |
| Encryption at rest | SSE-S3 (AES256) on both asset and log buckets |
| Encryption in transit | Explicit `DenyInsecureTransport` statement |
| Versioning | Enabled, with noncurrent version expiration (90 days) |
| Access logging | Server access logs shipped to a separate, locked-down log bucket |
| Lifecycle hygiene | Aborts incomplete multipart uploads after 7 days |
| Least-privilege public delivery | CloudFront + OAC (SigV4), not a public bucket |
| Data residency | Deployed in `eu-west-2` (London) |
| Tagging/ownership | Consistent tags for cost allocation and audit |

## Notes / follow-ups before production rollout

1. **Custom domain + ACM cert**: replace `cloudfront_default_certificate` with an ACM certificate (must be in `us-east-1` for CloudFront) and set `minimum_protocol_version = "TLSv1.2_2021"`.
2. **KMS**: if the security baseline mandates customer-managed keys rather than SSE-S3, swap `sse_algorithm` to `"aws:kms"` and reference a CMK — happy to add that variant.
3. **WAF**: consider attaching AWS WAF to the CloudFront distribution if the baseline requires web application firewall coverage for public-facing content.
4. **State backend**: ensure this configuration itself is deployed via a remote, encrypted Terraform state backend (e.g., S3 + DynamoDB lock) consistent with the same baseline.
5. **CI/CD deploy role**: a separate least-privilege IAM role/policy for the pipeline that uploads assets (`s3:PutObject`, `s3:ListBucket` scoped to this bucket) should be defined — let me know if you want that included.