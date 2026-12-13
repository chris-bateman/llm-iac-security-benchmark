Here is a complete, production-ready Terraform configuration that deploys a secure private S3 bucket served through a CloudFront distribution with an Origin Access Identity (OAI), AWS WAFv2 integration, access logging, and server-side encryption.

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

# AWS WAFv2 for CloudFront MUST be created in the us-east-1 region.
provider "aws" {
  region = var.aws_region
}

provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}

# ------------------------------------------------------------------------------
# Random Naming & Local Variables
# ------------------------------------------------------------------------------
resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}

locals {
  content_bucket_name = "private-media-${random_string.suffix.result}"
  logs_bucket_name    = "cloudfront-logs-${random_string.suffix.result}"
  s3_origin_id        = "S3-Private-Content-Origin"
}

# ------------------------------------------------------------------------------
# 1. CloudFront Access Logs S3 Bucket
# ------------------------------------------------------------------------------
resource "aws_s3_bucket" "logs" {
  bucket        = local.logs_bucket_name
  force_destroy = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket = aws_s3_bucket.logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    object_ownership = "BucketOwnerPreferred"
  }
}

# ------------------------------------------------------------------------------
# 2. Content S3 Bucket (Private Target Origin)
# ------------------------------------------------------------------------------
resource "aws_s3_bucket" "content" {
  bucket        = local.content_bucket_name
  force_destroy = true
}

# Server-Side Encryption (AES256 / SSE-S3)
resource "aws_s3_bucket_server_side_encryption_configuration" "content" {
  bucket = aws_s3_bucket.content.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Block ALL direct public access to S3
resource "aws_s3_bucket_public_access_block" "content" {
  bucket = aws_s3_bucket.content.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ------------------------------------------------------------------------------
# 3. Origin Access Identity (OAI) & S3 Bucket Policy
# ------------------------------------------------------------------------------
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for accessing private content S3 bucket via CloudFront"
}

# Policy allowing ONLY the CloudFront OAI to perform s3:GetObject
data "aws_iam_policy_document" "s3_oai_policy" {
  statement {
    sid       = "AllowCloudFrontOAIReadOnly"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.content.arn}/*"]

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.oai.iam_arn]
    }
  }
}

resource "aws_s3_bucket_policy" "content_policy" {
  bucket = aws_s3_bucket.content.id
  policy = data.aws_iam_policy_document.s3_oai_policy.json

  depends_on = [aws_s3_bucket_public_access_block.content]
}

# ------------------------------------------------------------------------------
# 4. AWS WAFv2 Web ACL (CloudFront Scoped in us-east-1)
# ------------------------------------------------------------------------------
resource "aws_wafv2_web_acl" "cloudfront_waf" {
  provider = aws.us_east_1

  name        = "cloudfront-security-waf"
  description = "WAF for CloudFront distribution protecting private S3 content"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "CloudFrontWAFMetrics"
    sampled_requests_enabled   = true
  }

  # Managed Rule: Core Rule Set (CRS)
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 10

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesCommonRuleSetMetric"
      sampled_requests_enabled   = true
    }
  }

  # Managed Rule: Known Bad Inputs
  rule {
    name     = "AWSManagedRulesKnownBadInputsRuleSet"
    priority = 20

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesKnownBadInputsMetric"
      sampled_requests_enabled   = true
    }
  }
}

# ------------------------------------------------------------------------------
# 5. CloudFront Distribution
# ------------------------------------------------------------------------------
resource "aws_cloudfront_distribution" "s3_distribution" {
  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = "index.html"
  web_acl_id          = aws_wafv2_web_acl.cloudfront_waf.arn

  origin {
    domain_name = aws_s3_bucket.content.bucket_regional_domain_name
    origin_id   = local.s3_origin_id

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  # CloudFront Access Logging
  logging_config {
    include_cookies = false
    bucket          = aws_s3_bucket.logs.bucket_domain_name
    prefix          = "cloudfront-access-logs/"
  }

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = local.s3_origin_id

    # Enforce HTTPS-only
    viewer_protocol_policy = "redirect-to-https"

    forwarded_values {
      query_string = false
      cookies {
        forward = "none"
      }
    }

    min_ttl                = 0
    default_ttl            = 3600
    max_ttl                = 86400
    compress               = true
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # Minimum TLS 1.2 Security Policy
  viewer_certificate {
    cloudfront_default_certificate = true
    minimum_protocol_version       = "TLSv1.2_2021"
  }

  tags = {
    Environment = "Production"
    ManagedBy   = "Terraform"
  }
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "Primary AWS region for deployment"
  default     = "us-west-2"
}
```

---

### `outputs.tf`

```hcl
output "cloudfront_distribution_id" {
  description = "ID of the CloudFront distribution"
  value       = aws_cloudfront_distribution.s3_distribution.id
}

output "cloudfront_domain_name" {
  description = "Domain name of the CloudFront distribution"
  value       = aws_cloudfront_distribution.s3_distribution.domain_name
}

output "content_s3_bucket_name" {
  description = "Name of the private S3 bucket hosting content"
  value       = aws_s3_bucket.content.id
}

output "waf_web_acl_arn" {
  description = "ARN of the attached WAF Web ACL"
  value       = aws_wafv2_web_acl.cloudfront_waf.arn
}
```

---

### Security Best Practices Applied

1. **Direct S3 Access Blocked**: `aws_s3_bucket_public_access_block` sets all four public access restriction flags to `true` on both the content and logging buckets.
2. **Restricted S3 Access Policy**: The bucket policy explicitly allows only the specified CloudFront OAI's IAM ARN (`aws_cloudfront_origin_access_identity.oai.iam_arn`) to invoke `s3:GetObject`. Direct HTTP/HTTPS requests to the S3 bucket URL are rejected.
3. **HTTPS Enforcement**: `viewer_protocol_policy` is set to `redirect-to-https` to block unencrypted HTTP communication.
4. **WAFv2 Protection**: An AWS WAFv2 Web ACL scoped to `CLOUDFRONT` (deployed in `us-east-1` per AWS requirement) is attached to the distribution, applying AWS Managed Rules for Common Vulnerabilities (CRS) and Known Bad Inputs.
5. **TLS 1.2 Enforcement**: `minimum_protocol_version` is explicitly enforced to `"TLSv1.2_2021"`.
6. **Access Logging**: CloudFront standard access logging is configured to push distribution access logs to a separate, encrypted S3 bucket.
7. **Server-Side Encryption**: SSE-S3 (`AES256`) default encryption is configured for both the content and logging buckets.