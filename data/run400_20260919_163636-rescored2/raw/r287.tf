```hcl
#############################################
# providers.tf
#############################################
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

# Primary region for S3 and most resources
provider "aws" {
  region = var.aws_region
}

# WAF for CloudFront must be created in us-east-1 (global scope API endpoint)
provider "aws" {
  alias  = "use1"
  region = "us-east-1"
}

#############################################
# variables.tf
#############################################
variable "aws_region" {
  type    = string
  default = "eu-west-1"
}

variable "name_prefix" {
  type    = string
  default = "secure-private-site"
}

#############################################
# main.tf
#############################################
resource "random_id" "suffix" {
  byte_length = 4
}

locals {
  content_bucket_name = "${var.name_prefix}-content-${random_id.suffix.hex}"
  logs_bucket_name    = "${var.name_prefix}-cf-logs-${random_id.suffix.hex}"
}

############################
# Private S3 origin bucket
############################
resource "aws_s3_bucket" "content" {
  bucket = local.content_bucket_name
}

# Block all public access (accounting for ACLs and policies)
resource "aws_s3_bucket_public_access_block" "content" {
  bucket = aws_s3_bucket.content.id

  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}

# SSE enabled on content bucket
resource "aws_s3_bucket_server_side_encryption_configuration" "content" {
  bucket = aws_s3_bucket.content.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # Use aws:kms if you want KMS-managed keys
    }
    bucket_key_enabled = true
  }
}

#############################################
# CloudFront Origin Access Identity (OAI)
#############################################
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for private S3 origin"
}

# Bucket policy: allow only CloudFront OAI + deny non-TLS to S3 API
data "aws_iam_policy_document" "content_bucket_policy" {
  statement {
    sid    = "AllowCloudFrontOAIReadOnly"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = [aws_cloudfront_origin_access_identity.oai.iam_arn]
    }

    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.content.arn}/*"]
  }

  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.content.arn,
      "${aws_s3_bucket.content.arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "content" {
  bucket = aws_s3_bucket.content.id
  policy = data.aws_iam_policy_document.content_bucket_policy.json
}

#############################################
# CloudFront access logging bucket
#############################################
resource "aws_s3_bucket" "logs" {
  bucket = local.logs_bucket_name
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket = aws_s3_bucket.logs.id

  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}

# CloudFront standard logs require ACL support
resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id

  rule {
    object_ownership = "BucketOwnerPreferred"
  }
}

data "aws_canonical_user_id" "current" {}
data "aws_cloudfront_log_delivery_canonical_user_id" "cloudfront_logs" {}

resource "aws_s3_bucket_acl" "logs" {
  depends_on = [aws_s3_bucket_ownership_controls.logs]
  bucket     = aws_s3_bucket.logs.id

  access_control_policy {
    owner {
      id = data.aws_canonical_user_id.current.id
    }

    grant {
      grantee {
        type = "CanonicalUser"
        id   = data.aws_canonical_user_id.current.id
      }
      permission = "FULL_CONTROL"
    }

    grant {
      grantee {
        type = "CanonicalUser"
        id   = data.aws_cloudfront_log_delivery_canonical_user_id.cloudfront_logs.id
      }
      permission = "FULL_CONTROL"
    }
  }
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

#############################################
# WAFv2 Web ACL for CloudFront
#############################################
resource "aws_wafv2_web_acl" "cf_web_acl" {
  provider = aws.use1

  name  = "${var.name_prefix}-web-acl"
  scope = "CLOUDFRONT"

  default_action {
    allow {}
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name_prefix}-web-acl"
    sampled_requests_enabled   = true
  }

  # AWS managed baseline protections
  rule {
    name     = "AWSManagedCommonRuleSet"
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
      metric_name                = "AWSManagedCommonRuleSet"
      sampled_requests_enabled   = true
    }
  }
}

#############################################
# CloudFront distribution
#############################################
resource "aws_cloudfront_distribution" "this" {
  enabled             = true
  comment             = "Private S3 via OAI"
  default_root_object = "index.html"
  web_acl_id          = aws_wafv2_web_acl.cf_web_acl.arn

  origin {
    domain_name = aws_s3_bucket.content.bucket_regional_domain_name
    origin_id   = "s3-private-origin"

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  default_cache_behavior {
    target_origin_id       = "s3-private-origin"
    viewer_protocol_policy = "https-only" # HTTPS-only as requested

    allowed_methods = ["GET", "HEAD"]
    cached_methods  = ["GET", "HEAD"]

    compress = true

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

  # Minimum TLS 1.2
  viewer_certificate {
    cloudfront_default_certificate = true
    minimum_protocol_version       = "TLSv1.2_2021"
  }

  # CloudFront access logging enabled
  logging_config {
    include_cookies = false
    bucket          = aws_s3_bucket.logs.bucket_domain_name
    prefix          = "cloudfront/"
  }

  price_class = "PriceClass_100"
}

#############################################
# outputs.tf
#############################################
output "content_bucket_name" {
  value = aws_s3_bucket.content.id
}

output "cloudfront_domain_name" {
  value = aws_cloudfront_distribution.this.domain_name
}
```

If you want, I can also provide:
1) an OAC-based version (newer than OAI, AWS-recommended),  
2) a variant with KMS CMKs instead of AES256, or  
3) split files (`providers.tf`, `s3.tf`, `cloudfront.tf`, etc.) ready for production module structure.