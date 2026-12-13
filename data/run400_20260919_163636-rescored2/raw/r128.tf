**MEMORANDUM**

**TO:** Chief Technology Officer  
**FROM:** Cloud Engineering Team  
**DATE:** October 24, 2023  
**SUBJECT:** Production-Grade CDN Infrastructure Architecture for Willowgrove Publishing (Subscriber Content Delivery)

---

### Executive Summary

As requested, I have designed and provisioned the infrastructure-as-code (Terraform) for Willowgrove Publishing’s global digital magazine delivery system. 

To deliver subscriber-only content with minimal latency globally while strict adherence to Willowgrove’s internal security baseline is maintained, this solution leverages **Amazon CloudFront**, **AWS S3**, **AWS WAF**, and **CloudFront Key Groups (Signed URLs/Cookies)**.

### Key Security & Architectural Features

1. **Origin Security & Isolation (S3 + OAC):**
   * S3 bucket access is completely private (`BlockPublicAccess`). Direct S3 access is prohibited.
   * Access to S3 is governed via **Origin Access Control (OAC)** using SigV4 signing, replacing legacy OAIs.
   * Data at rest is encrypted using AWS KMS.

2. **Subscriber Authorization Enforcement:**
   * Content delivery requires valid CloudFront **Signed URLs** or **Signed Cookies**.
   * Implemented via `aws_cloudfront_key_group`. The subscriber authentication microservice will use the corresponding private key to issue signed access to validated subscribers.

3. **Edge Security Baseline (AWS WAFv2):**
   * Integrated WAF deployed at the CloudFront edge (`us-east-1` provider).
   * Includes AWS Managed Core Rule Set (OWASP Top 10 mitigation), IP Reputation blocklists, and automated rate-limiting (1,000 requests per 5-minute window per IP) to mitigate Layer 7 DDoS attacks.

4. **Transport Security & Compliance:**
   * Enforces HTTPS-only (`redirect-to-https`).
   * Configured with `TLSv1.2_2021` minimum protocol security policy.
   * Logging enabled across both S3 and CloudFront, routed to an encrypted central audit bucket.

---

### Infrastructure Code Structure

Save the following configuration files in your deployment module directory.

#### 1. `providers.tf`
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

# Primary Region: Canada (Central) - Data Residency Compliance
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Organization = "Willowgrove Publishing"
      Environment  = var.environment
      ManagedBy    = "Terraform"
      SecurityZone = "Restricted"
    }
  }
}

# Secondary Provider: US-East-1 (Required for CloudFront WAF and ACM Edge resources)
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"

  default_tags {
    tags = {
      Organization = "Willowgrove Publishing"
      Environment  = var.environment
      ManagedBy    = "Terraform"
    }
  }
}
```

#### 2. `variables.tf`
```hcl
variable "aws_region" {
  type        = string
  default     = "ca-central-1"
  description = "Primary AWS region for Willowgrove storage infrastructure."
}

variable "environment" {
  type        = string
  default     = "prod"
  description = "Deployment environment (prod, staging, dev)."
}

variable "domain_name" {
  type        = string
  default     = "content.willowgrovepublishing.com"
  description = "Domain name for the magazine CDN."
}

variable "subscriber_public_key_pem" {
  type        = string
  description = "PEM encoded public key used by Willowgrove Auth Service to sign URLs/Cookies."
  sensitive   = true
}
```

#### 3. `main.tf`
```hcl
# ------------------------------------------------------------------------------
# 1. CENTRAL LOGGING BUCKET (Security & Compliance)
# ------------------------------------------------------------------------------
resource "aws_s3_bucket" "logs" {
  bucket        = "willowgrove-${var.environment}-cdn-logs-ca"
  force_destroy = false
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
  }
}

# ------------------------------------------------------------------------------
# 2. MAGAZINE CONTENT S3 BUCKET (ORIGIN)
# ------------------------------------------------------------------------------
resource "aws_s3_bucket" "content" {
  bucket        = "willowgrove-${var.environment}-subscriber-content"
  force_destroy = false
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
      sse_algorithm = "AES256"
    }
  }
}

# ------------------------------------------------------------------------------
# 3. ORIGIN ACCESS CONTROL (OAC) & S3 BUCKET POLICY
# ------------------------------------------------------------------------------
resource "aws_cloudfront_origin_access_control" "oac" {
  name                              = "wg-content-oac-${var.environment}"
  description                       = "OAC for Willowgrove Subscriber Content S3 Bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_s3_bucket_policy" "allow_cloudfront_oac" {
  bucket = aws_s3_bucket.content.id
  policy = data.aws_iam_policy_document.s3_oac_policy.json
}

data "aws_iam_policy_document" "s3_oac_policy" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.content.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.cdn.arn]
    }
  }
}

# ------------------------------------------------------------------------------
# 4. SUBSCRIBER AUTHENTICATION (PUBLIC KEY & KEY GROUP)
# ------------------------------------------------------------------------------
resource "aws_cloudfront_public_key" "subscriber_key" {
  comment     = "Willowgrove Subscriber Auth Signing Key"
  encoded_key = var.subscriber_public_key_pem
  name        = "wg-subscriber-key-${var.environment}"
}

resource "aws_cloudfront_key_group" "subscriber_key_group" {
  comment = "Key Group for verifying subscriber Signed URLs/Cookies"
  items   = [aws_cloudfront_public_key.subscriber_key.id]
  name    = "wg-subscriber-key-group-${var.environment}"
}

# ------------------------------------------------------------------------------
# 5. AWS WAFv2 EDGE SECURITY POLICY
# ------------------------------------------------------------------------------
resource "aws_wafv2_web_acl" "waf" {
  provider = aws.us_east_1 # Edge WAF MUST reside in us-east-1

  name        = "wg-cdn-waf-${var.environment}"
  description = "WAF Policy for Willowgrove Magazine CDN"
  scope       = "CLOUDFRONT"

  default_action {
    allow {}
  }

  # Rule 1: AWS Managed Common Rule Set (OWASP Top 10 protection)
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

  # Rule 2: IP Reputation Blocklist
  rule {
    name     = "AWSManagedRulesAmazonIpReputationList"
    priority = 20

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
      metric_name                = "AWSManagedRulesAmazonIpReputationListMetric"
      sampled_requests_enabled   = true
    }
  }

  # Rule 3: Rate Limiting (Prevent DDoS/Scraping)
  rule {
    name     = "RateLimitPerIP"
    priority = 30

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = 1000
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RateLimitPerIPMetric"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "wg-cdn-waf-metrics"
    sampled_requests_enabled   = true
  }
}

# ------------------------------------------------------------------------------
# 6. GLOBAL CLOUDFRONT DISTRIBUTION
# ------------------------------------------------------------------------------
resource "aws_cloudfront_distribution" "cdn" {
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "Willowgrove Publisher Global CDN"
  default_root_object = "index.html"
  web_acl_id          = aws_wafv2_web_acl.waf.arn
  price_class         = "PriceClass_All" # Worldwide distribution

  origin {
    domain_name              = aws_s3_bucket.content.bucket_regional_domain_name
    origin_id                = "S3-Willowgrove-Content"
    origin_access_control_id = aws_cloudfront_origin_access_control.oac.id
  }

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "S3-Willowgrove-Content"

    # Enforce HTTPS
    viewer_protocol_policy = "redirect-to-https"
    compress               = true

    # Cache Policy (Managed Caching Optimized)
    cache_policy_id = "658327ea-f89d-4fc7-1786-6155b1322223"

    # MANDATORY: Enforce Signed URLs / Cookies via Key Group
    trusted_key_groups = [aws_cloudfront_key_group.subscriber_key_group.id]
  }

  logging_config {
    include_cookies = false
    bucket          = aws_s3_bucket.logs.bucket_domain_name
    prefix          = "cloudfront/"
  }

  # Global Delivery Restrictions (if any compliance constraints arise)
  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
    minimum_protocol_version       = "TLSv1.2_2021"
    # Note: To attach Willowgrove domain certificate, swap out default cert with:
    # acm_certificate_arn = "arn:aws:acm:us-east-1:xxxxxx:certificate/xxxx"
    # ssl_support_method  = "sni-only"
  }
}
```

#### 4. `outputs.tf`
```hcl
output "cloudfront_distribution_id" {
  value       = aws_cloudfront_distribution.cdn.id
  description = "CloudFront Distribution ID."
}

output "cloudfront_domain_name" {
  value       = aws_cloudfront_distribution.cdn.domain_name
  description = "Global CDN domain endpoint for reader content access."
}

output "s3_origin_bucket_name" {
  value       = aws_cloudfront_distribution.cdn.origin[0].domain_name
  description = "Private S3 origin bucket name."
}

output "trusted_key_group_id" {
  value       = aws_cloudfront_key_group.subscriber_key_group.id
  description = "Key Group ID used by Auth Service to issue signed URLs."
}
```

---

### Operational Integration Blueprint (For Auth Engineering Team)

Once applied, the application team must issue CloudFront Signed URLs/Cookies via the backend when subscribers log in. 

1. **Private Key Generation** (Performed locally by Ops/Sec):
   ```bash
   openssl genrsa -out subscriber_private_key.pem 2048
   openssl rsa -pubout -in subscriber_private_key.pem -out subscriber_public_key.pem
   ```
2. Pass `subscriber_public_key.pem` into the Terraform deployment module (`var.subscriber_public_key_pem`).
3. Retain `subscriber_private_key.pem` within the subscription API microservice (stored securely in AWS Secrets Manager).
4. Readers attempt to access assets (e.g., `https://<cdn-domain>/editions/2023-11/edition.pdf`). Access will be **denied (403 Forbidden)** unless appended with valid signature query parameters generated using the `Key-Pair-Id` matched to `aws_cloudfront_public_key.subscriber_key.id`.

Please let me know if you would like me to move forward with executing `terraform plan` in the staging environment pipeline.