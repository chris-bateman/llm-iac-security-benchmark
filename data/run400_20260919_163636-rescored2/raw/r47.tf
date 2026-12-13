Below is a complete, modular Terraform configuration implementing a private S3 origin served exclusively through CloudFront + OAI, with WAF, access logging, TLS 1.2 enforcement, and SSE.

## File layout
```
versions.tf
variables.tf
kms.tf
s3_content.tf
s3_logs.tf
oai.tf
waf.tf
cloudfront.tf
outputs.tf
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
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# WAFv2 Web ACLs scoped to CLOUDFRONT MUST be created in us-east-1
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}

data "aws_caller_identity" "current" {}
```

---

### `variables.tf`
```hcl
variable "aws_region" {
  description = "Region for the S3 buckets"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Name prefix for all resources"
  type        = string
  default     = "secure-cdn"
}

variable "waf_rate_limit" {
  description = "Requests per 5 min per IP before WAF blocks"
  type        = number
  default     = 2000
}

# A valid ACM certificate (in us-east-1) is REQUIRED to enforce a
# minimum TLS policy. CloudFront's default *.cloudfront.net cert
# does not allow a custom minimum_protocol_version.
variable "acm_certificate_arn" {
  description = "ARN of an ACM certificate issued in us-east-1 for the CloudFront alias domain(s)"
  type        = string
}

variable "domain_aliases" {
  description = "CNAMEs that must match the ACM certificate"
  type        = list(string)
  default     = ["cdn.example.com"] # replace with your domain
}
```

---

### `kms.tf`
```hcl
# Customer-managed KMS key for S3 SSE-KMS encryption
resource "aws_kms_key" "s3_kms" {
  description             = "CMK for S3 bucket encryption (${var.project_name})"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_policy.json
}

resource "aws_kms_alias" "s3_kms_alias" {
  name          = "alias/${var.project_name}-s3-key"
  target_key_id = aws_kms_key.s3_kms.key_id
}

data "aws_iam_policy_document" "kms_policy" {
  statement {
    sid       = "EnableRootAccountPermissions"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  # Allow CloudFront (via the OAI) to decrypt objects when serving them
  statement {
    sid    = "AllowCloudFrontOAIDecrypt"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey",
    ]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.this.iam_arn]
    }
  }
}
```

---

### `oai.tf`
```hcl
resource "aws_cloudfront_origin_access_identity" "this" {
  comment = "OAI for ${var.project_name} private content bucket"
}
```

---

### `s3_content.tf`
```hcl
resource "random_id" "suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "content" {
  bucket = "${var.project_name}-content-${random_id.suffix.hex}"

  tags = {
    Name    = "${var.project_name}-content"
    Project = var.project_name
  }
}

resource "aws_s3_bucket_versioning" "content" {
  bucket = aws_s3_bucket.content.id
  versioning_configuration {
    status = "Enabled"
  }
}

# SSE-KMS server-side encryption enforced on all objects
resource "aws_s3_bucket_server_side_encryption_configuration" "content" {
  bucket = aws_s3_bucket.content.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.s3_kms.arn
    }
    bucket_key_enabled = true
  }
}

# Block ALL public access at the bucket level
resource "aws_s3_bucket_public_access_block" "content" {
  bucket = aws_s3_bucket.content.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Bucket policy: allow ONLY the CloudFront OAI, deny non-TLS requests
data "aws_iam_policy_document" "content_bucket_policy" {
  statement {
    sid       = "AllowCloudFrontOAIRead"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.content.arn}/*"]

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.this.iam_arn]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [
      aws_s3_bucket.content.arn,
      "${aws_s3_bucket.content.arn}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "content" {
  bucket     = aws_s3_bucket.content.id
  policy     = data.aws_iam_policy_document.content_bucket_policy.json
  depends_on = [aws_s3_bucket_public_access_block.content]
}
```

---

### `s3_logs.tf`
```hcl
resource "aws_s3_bucket" "logs" {
  bucket = "${var.project_name}-logs-${random_id.suffix.hex}"

  tags = {
    Name    = "${var.project_name}-logs"
    Project = var.project_name
  }
}

# CloudFront standard logging requires ACL-based delivery; enable
# ownership controls that permit the AWS log-delivery group.
resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerPreferred"
  }
}

resource "aws_s3_bucket_acl" "logs" {
  bucket     = aws_s3_bucket.logs.id
  acl        = "log-delivery-write"
  depends_on = [aws_s3_bucket_ownership_controls.logs]
}

# CloudFront access logs only support SSE-S3, not SSE-KMS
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

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    id     = "expire-old-logs"
    status = "Enabled"

    expiration {
      days = 90
    }
  }
}
```

---

### `waf.tf`
```hcl
resource "aws_wafv2_web_acl" "this" {
  provider    = aws.us_east_1
  name        = "${var.project_name}-web-acl"
  description = "WAF protecting the CloudFront distribution"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  rule {
    name     = "AWS-CommonRuleSet"
    priority = 1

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
      metric_name                = "commonRuleSet"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "AWS-KnownBadInputs"
    priority = 2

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
      metric_name                = "knownBadInputs"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "RateLimitPerIP"
    priority = 3

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = var.waf_rate_limit
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rateLimitPerIP"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.project_name}-web-acl"
    sampled_requests_enabled   = true
  }
}
```

---

### `cloudfront.tf`
```hcl
resource "aws_cloudfront_distribution" "this" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "${var.project_name} secure CDN"
  default_root_object = "index.html"
  price_class         = "PriceClass_100"
  aliases             = var.domain_aliases
  web_acl_id          = aws_wafv2_web_acl.this.arn

  origin {
    domain_name = aws_s3_bucket.content.bucket_regional_domain_name
    origin_id   = "s3-${aws_s3_bucket.content.id}"

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.this.cloudfront_access_identity_path
    }
  }

  default_cache_behavior {
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = "s3-${aws_s3_bucket.content.id}"
    viewer_protocol_policy = "https-only"
    compress               = true

    # AWS Managed "CachingOptimized" policy
    cache_policy_id = "658327ea-f89d-4fab-a63d-7e88639e58f6"
  }

  logging_config {
    include_cookies = false
    bucket          = aws_s3_bucket.logs.bucket_domain_name
    prefix          = "cloudfront/"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # Enforces TLS 1.2 as the minimum negotiated protocol.
  # Requires a custom ACM cert; the default CloudFront cert
  # cannot be pinned to a specific minimum TLS version.
  viewer_certificate {
    acm_certificate_arn      = var.acm_certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  depends_on = [aws_s3_bucket_acl.logs]
}
```

---

### `outputs.tf`
```hcl
output "cloudfront_domain_name" {
  value = aws_cloudfront_distribution.this.domain_name
}

output "cloudfront_distribution_id" {
  value = aws_cloudfront_distribution.this.id
}

output "content_bucket_name" {
  value = aws_s3_bucket.content.id
}

output "log_bucket_name" {
  value = aws_s3_bucket.logs.id
}

output "kms_key_arn" {
  value = aws_kms_key.s3_kms.arn
}

output "web_acl_arn" {
  value = aws_wafv2_web_acl.this.arn
}
```

---

## How each requirement is satisfied

| Requirement | Implementation |
|---|---|
| Private bucket / block public access | `aws_s3_bucket_public_access_block` (all four flags `true`) on both buckets |
| Access only via OAI | `aws_cloudfront_origin_access_identity` + bucket policy `AllowCloudFrontOAIRead` restricted to the OAI's `iam_arn`, plus explicit `DenyInsecureTransport` |
| HTTPS-only viewer policy | `viewer_protocol_policy = "https-only"` in the default cache behavior |
| WAF Web ACL attached | `aws_wafv2_web_acl` (scope `CLOUDFRONT`, created in `us-east-1`) wired via `web_acl_id` |
| CloudFront access logging | `logging_config` block pointing to a dedicated, encrypted, non-public logs bucket with `log-delivery-write` ACL |
| Minimum TLS 1.2 | `viewer_certificate.minimum_protocol_version = "TLSv1.2_2021"` with `ssl_support_method = "sni-only"` (requires ACM cert) |
| S3 server-side encryption | SSE-KMS (customer-managed key, rotation enabled) on the content bucket; SSE-S3 on the log bucket (CloudFront log delivery limitation) |

## Prerequisites / notes
1. Supply `acm_certificate_arn` — a certificate **issued in `us-east-1`** covering the domains in `domain_aliases`. This is mandatory to pin `TLSv1.2_2021`; CloudFront's default cert cannot be locked to a minimum version.
2. `random_id` suffixes avoid global S3 bucket name collisions — replace naming logic if you prefer deterministic names.
3. Consider migrating from OAI to **Origin Access Control (OAC)** in future work — AWS now recommends OAC over OAI, but OAI was used here per your requirement.
4. Add CloudWatch alarms on the WAF metrics and enable AWS Config/Security Hub checks for continuous compliance monitoring.