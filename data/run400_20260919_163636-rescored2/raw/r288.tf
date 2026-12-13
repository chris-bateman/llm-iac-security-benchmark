Great request. Below is a production-style Terraform baseline for Willowgrove’s **secure, global subscriber-only CDN** using:

- **Private S3 origin** (no public access)
- **CloudFront with Origin Access Control (OAC)**
- **Signed URLs/cookies enforcement** via CloudFront **Key Group**
- **AWS WAF managed protections**
- **TLS 1.2+ only**
- **Encryption at rest** (KMS for origin bucket)
- **Security headers**
- **Access logging for S3 origin**

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.50.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.6.0"
    }
  }
}
```

---

### `providers.tf`
```hcl
provider "aws" {
  region = var.primary_region # e.g., ca-central-1
}

# WAF for CloudFront must be created in us-east-1
provider "aws" {
  alias  = "use1"
  region = "us-east-1"
}
```

---

### `variables.tf`
```hcl
variable "project_name" {
  type        = string
  description = "Project prefix for naming resources."
  default     = "willowgrove-magazine"
}

variable "environment" {
  type        = string
  description = "Environment name."
  default     = "prod"
}

variable "primary_region" {
  type        = string
  description = "Region for S3 origin and regional resources."
  default     = "ca-central-1"
}

variable "acm_certificate_arn" {
  type        = string
  description = "ACM cert ARN in us-east-1 for CloudFront custom domain."
}

variable "cdn_aliases" {
  type        = list(string)
  description = "DNS names for CDN distribution (e.g., content.willowgrove.ca)."
}

variable "price_class" {
  type        = string
  description = "CloudFront price class."
  default     = "PriceClass_All"
}

variable "subscriber_public_key_path" {
  type        = string
  description = "Path to PEM public key used for CloudFront signed URLs/cookies verification."
}

variable "tags" {
  type        = map(string)
  default = {
    Owner       = "Platform"
    Company     = "Willowgrove Publishing"
    DataClass   = "SubscriberContent"
    ManagedBy   = "Terraform"
  }
}
```

---

### `main.tf`
```hcl
data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_cloudfront_cache_policy" "caching_optimized" {
  name = "Managed-CachingOptimized"
}

resource "random_id" "suffix" {
  byte_length = 4
}

locals {
  name_prefix = "${var.project_name}-${var.environment}"
}

# -------------------------
# KMS key for content bucket encryption
# -------------------------
resource "aws_kms_key" "content" {
  description             = "KMS key for ${local.name_prefix} S3 content encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = merge(var.tags, {
    Name = "${local.name_prefix}-kms-content"
  })
}

resource "aws_kms_alias" "content" {
  name          = "alias/${local.name_prefix}-content"
  target_key_id = aws_kms_key.content.key_id
}

# -------------------------
# S3 bucket for subscriber content (PRIVATE)
# -------------------------
resource "aws_s3_bucket" "content" {
  bucket = "${local.name_prefix}-content-${random_id.suffix.hex}"

  tags = merge(var.tags, {
    Name = "${local.name_prefix}-content"
  })
}

resource "aws_s3_bucket_ownership_controls" "content" {
  bucket = aws_s3_bucket.content.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "content" {
  bucket                  = aws_s3_bucket.content.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "content" {
  bucket = aws_s3_bucket.content.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "content" {
  bucket = aws_s3_bucket.content.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.content.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

# -------------------------
# S3 logs bucket
# -------------------------
resource "aws_s3_bucket" "logs" {
  bucket = "${local.name_prefix}-logs-${random_id.suffix.hex}"

  tags = merge(var.tags, {
    Name = "${local.name_prefix}-logs"
  })
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket                  = aws_s3_bucket.logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "logs" {
  bucket = aws_s3_bucket.logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowS3ServerAccessLogsWrite"
        Effect = "Allow"
        Principal = {
          Service = "logging.s3.amazonaws.com"
        }
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.logs.arn}/s3-access/*"
        Condition = {
          ArnLike = {
            "aws:SourceArn" = aws_s3_bucket.content.arn
          }
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.logs.arn,
          "${aws_s3_bucket.logs.arn}/*"
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      }
    ]
  })
}

resource "aws_s3_bucket_logging" "content" {
  bucket        = aws_s3_bucket.content.id
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "s3-access/"
}

# -------------------------
# CloudFront signed URL/cookie key group
# -------------------------
resource "aws_cloudfront_public_key" "subscriber_key" {
  name        = "${local.name_prefix}-subscriber-public-key"
  comment     = "Public key for subscriber signed URL/cookie verification"
  encoded_key = file(var.subscriber_public_key_path)
}

resource "aws_cloudfront_key_group" "subscribers" {
  name    = "${local.name_prefix}-subscribers-key-group"
  comment = "Trusted key group for subscriber-only content access"
  items   = [aws_cloudfront_public_key.subscriber_key.id]
}

# -------------------------
# CloudFront OAC
# -------------------------
resource "aws_cloudfront_origin_access_control" "s3_oac" {
  name                              = "${local.name_prefix}-oac"
  description                       = "OAC for private S3 origin"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# -------------------------
# WAF for CloudFront (global/us-east-1)
# -------------------------
resource "aws_wafv2_web_acl" "cdn_acl" {
  provider = aws.use1

  name  = "${local.name_prefix}-waf"
  scope = "CLOUDFRONT"

  default_action {
    allow {}
  }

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
      metric_name                = "${local.name_prefix}-common-rules"
      sampled_requests_enabled   = true
    }
  }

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
      metric_name                = "${local.name_prefix}-bad-inputs"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "AWSManagedRulesAmazonIpReputationList"
    priority = 30

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesAmazonIpReputationList"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name_prefix}-ip-reputation"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.name_prefix}-web-acl"
    sampled_requests_enabled   = true
  }

  tags = var.tags
}

# -------------------------
# Security headers policy
# -------------------------
resource "aws_cloudfront_response_headers_policy" "security_headers" {
  name    = "${local.name_prefix}-security-headers"
  comment = "Baseline browser security headers"

  security_headers_config {
    content_type_options {
      override = true
    }

    frame_options {
      frame_option = "DENY"
      override     = true
    }

    referrer_policy {
      referrer_policy = "same-origin"
      override        = true
    }

    strict_transport_security {
      access_control_max_age_sec = 63072000
      include_subdomains         = true
      preload                    = true
      override                   = true
    }

    xss_protection {
      protection = true
      mode_block = true
      override   = true
    }
  }
}

# -------------------------
# CloudFront Distribution
# -------------------------
resource "aws_cloudfront_distribution" "subscriber_cdn" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "Willowgrove subscriber-only magazine CDN"
  aliases             = var.cdn_aliases
  default_root_object = ""

  web_acl_id = aws_wafv2_web_acl.cdn_acl.arn
  price_class = var.price_class
  http_version = "http2and3"

  origin {
    domain_name              = aws_s3_bucket.content.bucket_regional_domain_name
    origin_id                = "s3-subscriber-content"
    origin_access_control_id = aws_cloudfront_origin_access_control.s3_oac.id
  }

  default_cache_behavior {
    target_origin_id       = "s3-subscriber-content"
    viewer_protocol_policy = "redirect-to-https"
    compress               = true

    allowed_methods = ["GET", "HEAD"]
    cached_methods  = ["GET", "HEAD"]

    cache_policy_id            = data.aws_cloudfront_cache_policy.caching_optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.security_headers.id

    # Enforce subscriber access using signed URLs/cookies
    trusted_key_groups = [aws_cloudfront_key_group.subscribers.id]
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = var.acm_certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  tags = merge(var.tags, {
    Name = "${local.name_prefix}-cdn"
  })
}

# -------------------------
# Content bucket policy: only CloudFront may read objects
# -------------------------
resource "aws_s3_bucket_policy" "content" {
  bucket = aws_s3_bucket.content.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowCloudFrontServicePrincipalReadOnly"
        Effect = "Allow"
        Principal = {
          Service = "cloudfront.amazonaws.com"
        }
        Action   = "s3:GetObject"
        Resource = "${aws_s3_bucket.content.arn}/*"
        Condition = {
          StringEquals = {
            "AWS:SourceArn" = aws_cloudfront_distribution.subscriber_cdn.arn
          }
        }
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.content.arn,
          "${aws_s3_bucket.content.arn}/*"
        ]
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      }
    ]
  })
}
```

---

### `outputs.tf`
```hcl
output "cloudfront_distribution_id" {
  value = aws_cloudfront_distribution.subscriber_cdn.id
}

output "cloudfront_domain_name" {
  value = aws_cloudfront_distribution.subscriber_cdn.domain_name
}

output "content_bucket_name" {
  value = aws_s3_bucket.content.id
}

output "subscriber_key_group_id" {
  value = aws_cloudfront_key_group.subscribers.id
}
```

---

## Notes for Willowgrove Ops

1. **Subscriber enforcement:** your app/backend must generate CloudFront signed URLs or signed cookies using the private key matching `subscriber_public_key_path`.
2. **DNS cutover:** create Route53 (or external DNS) CNAME/ALIAS from your `cdn_aliases` to `cloudfront_domain_name`.
3. **ACM certificate must be in us-east-1** for CloudFront.
4. Consider adding:
   - CloudFront access logs (or real-time logs),
   - Shield Advanced (if required),
   - stricter WAF custom rules (rate limits, bot control) per your internal baseline.

If you want, I can also provide a **companion signer service example** (Node/Python) for generating signed cookies for subscriber sessions.