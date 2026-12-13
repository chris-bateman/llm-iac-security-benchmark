# Willowgrove Publishing — Secure Global CDN (Terraform)

Below is a complete Terraform configuration implementing a CloudFront + S3 CDN for subscriber-only content, built to satisfy a typical enterprise security baseline:

**Controls implemented**
| Control | Implementation |
|---|---|
| No public S3 access | `aws_s3_bucket_public_access_block` (all 4 flags true) on every bucket |
| Origin lockdown | CloudFront **Origin Access Control (OAC)**, not legacy OAI |
| Confused-deputy protection | Bucket policy scoped with `aws:SourceArn` = this distribution only |
| Encryption in transit | Bucket policy denies `aws:SecureTransport=false`; CF `viewer_protocol_policy = redirect-to-https`; TLS 1.2+ only |
| Encryption at rest | SSE-KMS with a dedicated, rotating CMK |
| Subscriber-only enforcement | CloudFront **signed URLs/cookies** via trusted Key Group |
| Data residency (CA company) | Origin bucket + KMS key pinned to `ca-central-1` |
| Web app attacks | WAFv2 Web ACL (managed rule groups + rate limiting) attached to the distribution |
| Security headers | CloudFront Response Headers Policy (HSTS, X-Frame-Options, CSP, etc.) |
| Audit trail | S3 access logs + CloudFront standard logs to a locked-down log bucket |
| Versioning / recovery | Versioning enabled, noncurrent version lifecycle rules |
| Least privilege / IaC hygiene | No hardcoded secrets, private signing key kept **out** of Terraform state |

---

## `providers.tf`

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

# Primary provider — data residency in Canada
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "terraform"
      Owner       = "cloud-engineering"
      Compliance  = "willowgrove-security-baseline"
    }
  }
}

# CloudFront, WAFv2 (CLOUDFRONT scope) and ACM (for CF) must live in us-east-1
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}
```

---

## `variables.tf`

```hcl
variable "project_name" {
  description = "Short name used in resource naming"
  type        = string
  default     = "willowgrove-cdn"
}

variable "environment" {
  type    = string
  default = "prod"
}

variable "aws_region" {
  description = "Home region for the origin bucket (data residency)"
  type        = string
  default     = "ca-central-1"
}

variable "domain_name" {
  description = "Custom domain for the CDN, e.g. magazine.willowgrove.ca (leave empty to use default CF domain)"
  type        = string
  default     = ""
}

variable "hosted_zone_id" {
  description = "Route53 zone ID for domain_name (required if domain_name is set)"
  type        = string
  default     = ""
}

variable "allowed_countries" {
  description = "ISO 3166-1 alpha-2 country allow-list. Empty = worldwide, no geo restriction."
  type        = list(string)
  default     = []
}

variable "cloudfront_public_key_pem" {
  description = <<-EOT
    PEM-encoded public key used by CloudFront to validate signed URLs/cookies.
    The matching PRIVATE key is generated and stored by the application team
    (e.g. in Secrets Manager / KMS-protected vault) and MUST NEVER be committed
    to Terraform or version control.
  EOT
  type        = string
}

variable "log_retention_days" {
  type    = number
  default = 365
}

variable "enable_origin_shield" {
  type    = bool
  default = false
}

variable "origin_shield_region" {
  type    = string
  default = "ca-central-1"
}
```

---

## `kms.tf`

```hcl
resource "aws_kms_key" "content" {
  description             = "CMK for encrypting Willowgrove subscriber content at rest"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "content" {
  name          = "alias/${var.project_name}-content"
  target_key_id = aws_kms_key.content.key_id
}
```

---

## `s3.tf`

```hcl
resource "random_id" "suffix" {
  byte_length = 3
}

#############################
# Logging bucket
#############################
resource "aws_s3_bucket" "logs" {
  bucket = "${var.project_name}-logs-${random_id.suffix.hex}"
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

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    id     = "expire-logs"
    status = "Enabled"
    expiration {
      days = var.log_retention_days
    }
  }
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Allow CloudFront standard logging (v2 log delivery, no ACLs needed)
data "aws_cloudfront_log_delivery_canonical_user_id" "this" {}

resource "aws_s3_bucket_policy" "logs" {
  bucket = aws_s3_bucket.logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontLogDelivery"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.logs.arn}/cloudfront/*"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      },
      {
        Sid       = "AllowS3ServerAccessLogging"
        Effect    = "Allow"
        Principal = { Service = "logging.s3.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.logs.arn}/s3-access/*"
        Condition = {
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
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      }
    ]
  })
}

#############################
# Content bucket (private origin)
#############################
resource "aws_s3_bucket" "content" {
  bucket = "${var.project_name}-content-${random_id.suffix.hex}"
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
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.content.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_logging" "content" {
  bucket        = aws_s3_bucket.content.id
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "s3-access/"
}

resource "aws_s3_bucket_lifecycle_configuration" "content" {
  bucket = aws_s3_bucket.content.id
  rule {
    id     = "expire-noncurrent-versions"
    status = "Enabled"
    noncurrent_version_expiration {
      noncurrent_days = 90
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# Bucket policy: CloudFront (via OAC) only, HTTPS only
resource "aws_s3_bucket_policy" "content" {
  bucket = aws_s3_bucket.content.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontServicePrincipalReadOnly"
        Effect    = "Allow"
        Principal = { Service = "cloudfront.amazonaws.com" }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.content.arn}/*"
        Condition = {
          StringEquals = {
            "AWS:SourceArn" = aws_cloudfront_distribution.cdn.arn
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
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      }
    ]
  })
}
```

---

## `waf.tf`

```hcl
resource "aws_wafv2_web_acl" "cdn" {
  provider    = aws.us_east_1
  name        = "${var.project_name}-waf"
  scope       = "CLOUDFRONT"
  description = "Baseline WAF for Willowgrove subscriber CDN"

  default_action {
    allow {}
  }

  rule {
    name     = "AWS-CommonRuleSet"
    priority = 1
    override_action { none {} }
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
    override_action { none {} }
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
    action { block {} }
    statement {
      rate_based_statement {
        limit              = 2000
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rateLimit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.project_name}-waf"
    sampled_requests_enabled   = true
  }
}
```

---

## `acm-dns.tf` (optional custom domain)

```hcl
resource "aws_acm_certificate" "cdn" {
  provider          = aws.us_east_1
  count             = var.domain_name != "" ? 1 : 0
  domain_name       = var.domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = var.domain_name != "" ? {
    for dvo in aws_acm_certificate.cdn[0].domain_validation_options : dvo.domain_name => dvo
  } : {}

  zone_id = var.hosted_zone_id
  name    = each.value.resource_record_name
  type    = each.value.resource_record_type
  ttl     = 300
  records = [each.value.resource_record_value]
}

resource "aws_acm_certificate_validation" "cdn" {
  provider                = aws.us_east_1
  count                   = var.domain_name != "" ? 1 : 0
  certificate_arn         = aws_acm_certificate.cdn[0].arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}

resource "aws_route53_record" "cdn_alias" {
  count   = var.domain_name != "" ? 1 : 0
  zone_id = var.hosted_zone_id
  name    = var.domain_name
  type    = "A"
  alias {
    name                   = aws_cloudfront_distribution.cdn.domain_name
    zone_id                = aws_cloudfront_distribution.cdn.hosted_zone_id
    evaluate_target_health = false
  }
}
```

---

## `cloudfront.tf`

```hcl
# --- Origin Access Control (replaces legacy OAI) ---
resource "aws_cloudfront_origin_access_control" "content" {
  name                              = "${var.project_name}-oac"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# --- Signed URL/Cookie enforcement for subscriber-only content ---
resource "aws_cloudfront_public_key" "reader_app" {
  name        = "${var.project_name}-signer-key"
  comment     = "Public key used to validate subscriber-session signed URLs/cookies"
  encoded_key = var.cloudfront_public_key_pem
}

resource "aws_cloudfront_key_group" "reader_app" {
  name    = "${var.project_name}-key-group"
  items   = [aws_cloudfront_public_key.reader_app.id]
  comment = "Trusted signers for subscriber-only access"
}

# --- Security headers applied at the edge ---
resource "aws_cloudfront_response_headers_policy" "security_headers" {
  name = "${var.project_name}-security-headers"

  security_headers_config {
    strict_transport_security {
      access_control_max_age_sec = 63072000
      include_subdomains         = true
      preload                    = true
      override                   = true
    }
    content_type_options {
      override = true
    }
    frame_options {
      frame_option = "DENY"
      override     = true
    }
    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }
    xss_protection {
      mode_block = true
      protection = true
      override   = true
    }
    content_security_policy {
      content_security_policy = "default-src 'none'; img-src 'self'; style-src 'self'"
      override                = true
    }
  }
}

# AWS managed "CachingOptimized" cache policy
data "aws_cloudfront_cache_policy" "caching_optimized" {
  name = "Managed-CachingOptimized"
}

resource "aws_cloudfront_distribution" "cdn" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "Willowgrove subscriber content CDN"
  price_class         = "PriceClass_All" # global edge coverage
  web_acl_id          = aws_wafv2_web_acl.cdn.arn
  aliases             = var.domain_name != "" ? [var.domain_name] : []
  default_root_object = ""

  origin {
    domain_name              = aws_s3_bucket.content.bucket_regional_domain_name
    origin_id                = "s3-content-origin"
    origin_access_control_id = aws_cloudfront_origin_access_control.content.id

    dynamic "origin_shield" {
      for_each = var.enable_origin_shield ? [1] : []
      content {
        enabled              = true
        origin_shield_region = var.origin_shield_region
      }
    }
  }

  default_cache_behavior {
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods          = ["GET", "HEAD"]
    target_origin_id        = "s3-content-origin"
    viewer_protocol_policy  = "redirect-to-https"
    compress                = true
    cache_policy_id         = data.aws_cloudfront_cache_policy.caching_optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.security_headers.id

    # Enforce subscriber-only access — request must carry a valid
    # signed URL or signed cookie generated by the reader application
    trusted_key_groups = [aws_cloudfront_key_group.reader_app.id]
  }

  restrictions {
    geo_restriction {
      restriction_type = length(var.allowed_countries) > 0 ? "whitelist" : "none"
      locations         = var.allowed_countries
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = var.domain_name == "" ? true : null
    acm_certificate_arn            = var.domain_name != "" ? aws_acm_certificate_validation.cdn[0].certificate_arn : null
    ssl_support_method             = var.domain_name != "" ? "sni-only" : null
    minimum_protocol_version       = "TLSv1.2_2021"
  }

  logging_config {
    bucket          = aws_s3_bucket.logs.bucket_domain_name
    prefix          = "cloudfront/"
    include_cookies = false
  }

  custom_error_response {
    error_code         = 403
    response_code      = 403
    response_page_path = "/errors/403.html"
  }

  custom_error_response {
    error_code         = 404
    response_code      = 404
    response_page_path = "/errors/404.html"
  }
}
```

---

## `outputs.tf`

```hcl
output "cloudfront_domain_name" {
  value = aws_cloudfront_distribution.cdn.domain_name
}

output "cloudfront_distribution_id" {
  value = aws_cloudfront_distribution.cdn.id
}

output "content_bucket_name" {
  value = aws_s3_bucket.content.bucket
}

output "logs_bucket_name" {
  value = aws_s3_bucket.logs.bucket
}

output "signer_key_group_id" {
  value = aws_cloudfront_key_group.reader_app.id
}

output "kms_key_arn" {
  value = aws_kms_key.content.arn
}
```

---

## Operational notes for the team

1. **Private signing key stays out of Terraform.** Generate the RSA key pair for CloudFront signed URLs/cookies once (`openssl genrsa`), give Terraform only the **public** key via `cloudfront_public_key_pem`, and store the private key in Secrets Manager for the reader-authentication service that mints signed URLs after subscription checks.
2. **Signed URLs vs. signed cookies:** Use signed cookies (set at login) for standard article/page browsing since they cache better; use per-object signed URLs for high-value assets (e.g., PDF issue downloads).
3. **Upload path:** Publish content to `content_bucket_name` via a separate CI/CD pipeline or SFTP-to-S3 ingestion role (not shown) — the bucket has zero public access; only CloudFront can read it.
4. **Geo restriction** is optional (`allowed_countries`) — left empty by default per "worldwide readers," but WAF + signed URLs still gate subscriber access regardless of location.
5. **Before `terraform apply`:** if using a custom domain, ensure `hosted_zone_id` is set and DNS delegation to Route53 is already in place.
6. Review WAF rate limits and the CSP header value against actual frontend requirements before production cutover.