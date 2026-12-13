Here is a complete Terraform configuration that sets up a private S3 bucket served securely through a CloudFront distribution using an **Origin Access Identity (OAI)**.

> **Note:** Make sure to replace `"my-unique-bucket-name-xyz123"` with a globally unique bucket name.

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
  region = "us-east-1"
}

# -----------------------------------------------------------------------------
# 1. S3 Bucket Configuration
# -----------------------------------------------------------------------------

# Create the private S3 bucket
resource "aws_s3_bucket" "private_bucket" {
  bucket        = "my-unique-bucket-name-xyz123" # Must be globally unique
  force_destroy = true                          # Allows deletion of bucket even if full (optional)
}

# Block all public access to the S3 bucket
resource "aws_s3_bucket_public_access_block" "private_bucket_access" {
  bucket = aws_s3_bucket.private_bucket.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# -----------------------------------------------------------------------------
# 2. CloudFront Origin Access Identity (OAI)
# -----------------------------------------------------------------------------

# Create the OAI resource
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for serving private S3 bucket content via CloudFront"
}

# -----------------------------------------------------------------------------
# 3. S3 Bucket Policy for OAI Access
# -----------------------------------------------------------------------------

# IAM Policy Document allowing the OAI to read objects from the bucket
data "aws_iam_policy_document" "s3_policy" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.private_bucket.arn}/*"]

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.oai.iam_arn]
    }
  }
}

# Attach the policy to the S3 bucket
resource "aws_s3_bucket_policy" "private_bucket_policy" {
  bucket = aws_s3_bucket.private_bucket.id
  policy = data.aws_iam_policy_document.s3_policy.json
}

# -----------------------------------------------------------------------------
# 4. CloudFront Distribution
# -----------------------------------------------------------------------------

resource "aws_cloudfront_distribution" "s3_distribution" {
  origin {
    # Use bucket_regional_domain_name to prevent standard endpoint redirect issues
    domain_name = aws_s3_bucket.private_bucket.bucket_regional_domain_name
    origin_id   = "S3-${aws_s3_bucket.private_bucket.id}"

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = "index.html"

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "S3-${aws_s3_bucket.private_bucket.id}"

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

  # Lowest price class (US, Canada, Europe)
  price_class = "PriceClass_100"

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # Use the default CloudFront SSL certificate (*.cloudfront.net)
  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

# -----------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------

output "s3_bucket_name" {
  description = "Name of the S3 bucket"
  value       = aws_s3_bucket.private_bucket.id
}

output "cloudfront_domain_name" {
  description = "Domain name of the CloudFront distribution"
  value       = aws_cloudfront_distribution.s3_distribution.domain_name
}
```

### What this configuration does:
1. **Private S3 Bucket:** Creates an S3 bucket and enforces full public access blocking (`aws_s3_bucket_public_access_block`).
2. **Origin Access Identity (OAI):** Generates a special CloudFront identity (`aws_cloudfront_origin_access_identity`).
3. **Bucket Policy:** Adds an S3 bucket policy allowing **only** this OAI to perform `s3:GetObject` calls on objects within the bucket. Direct access to the S3 URL remains blocked.
4. **CloudFront Distribution:** Creates a distribution referencing the S3 bucket and attaches the OAI configuration to secure the origin endpoint.

---

### *Best Practice Recommendation Note:*
*AWS recommends using **Origin Access Control (OAC)** instead of OAI for newer CloudFront deployments because OAC supports SSE-KMS, dynamic requests, and all S3 regions. OAI is legacy, but still fully supported and functional for basic static content hosting.*