Here's a secure Terraform configuration that implements a private S3 bucket served via CloudFront with an Origin Access Identity (OAI), following AWS security best practices.

```hcl
# Provider configuration
provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Name for the S3 bucket (must be globally unique)"
  type        = string
}

variable "waf_web_acl_arn" {
  description = "ARN of the WAF Web ACL to attach to CloudFront distribution"
  type        = string
  default     = ""
}

# S3 Bucket with server-side encryption and public access blocked
resource "aws_s3_bucket" "private_content" {
  bucket = var.bucket_name
  force_destroy = true
}

# S3 Bucket Versioning (optional but recommended)
resource "aws_s3_bucket_versioning" "private_content" {
  bucket = aws_s3_bucket.private_content.id
  versioning_configuration {
    status = "Enabled"
  }
}

# S3 Bucket Server-Side Encryption Configuration
resource "aws_s3_bucket_server_side_encryption_configuration" "private_content" {
  bucket = aws_s3_bucket.private_content.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
      # Optional: specify a KMS key instead of default S3 key
      # kms_master_key_id = aws_kms_key.s3_encryption.arn
    }
  }
}

# Block all public access to S3 bucket
resource "aws_s3_bucket_public_access_block" "private_content" {
  bucket = aws_s3_bucket.private_content.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# CloudFront Origin Access Identity (OAI)
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for private S3 bucket access"
}

# CloudFront Distribution
resource "aws_cloudfront_distribution" "private_s3_distribution" {
  origin {
    domain_name = aws_s3_bucket.private_content.bucket_regional_domain_name
    origin_id   = "s3-private-origin"

    # S3 origin specific settings
    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  # Default cache behavior
  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "s3-private-origin"

    # Security: HTTPS only, TLS 1.2 minimum
    viewer_protocol_policy = "https-only"
    forwarded_values {
      query_string = false
      headers      = []
      cookies {
        forward = "none"
      }
    }

    # Enable compression
    compress = true

    # Minimum TTL 0, default 86400 (1 day), max 1 year
    min_ttl                = 0
    default_ttl            = 86400
    max_ttl                = 31536000
    smooth_streaming       = false
    allowed_methods        = ["GET", "HEAD", "OPTIONS"]
    cached_methods         = ["GET", "HEAD", "OPTIONS"]
  }

  # Additional cache behaviors can be added here as needed

  # Security settings
  price_class = "PriceClass_100" # Cost-effective, covers most regions

  # Enable CloudFront access logging
  logging_config {
    include_cookies = false
    bucket          = aws_s3_bucket.cloudfront_logs.bucket
    prefix          = "cloudfront-logs/"
  }

  # Viewer certificate configuration
  viewer_certificate {
    cloudfront_default_certificate = true
    minimum_protocol_version       = "TLSv1.2_2021" # Enforce TLS 1.2 minimum
  }

  # Restrict to HTTPS for all viewer requests
  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # Enable WAF Web ACL if provided
  web_acl_id = var.waf_web_acl_arn != "" ? var.waf_web_acl_arn : null

  # Distribution settings
  enabled             = true
  is_ipv6_enabled     = true
  comment             = "Secure CloudFront distribution for private S3 content"
  default_root_object = ""

  # Tags for resource identification
  tags = {
    Name        = "Secure-CloudFront-Distribution"
    Environment = "production"
  }
}

# S3 Bucket for CloudFront access logs
resource "aws_s3_bucket" "cloudfront_logs" {
  bucket        = "${var.bucket_name}-cloudfront-logs"
  force_destroy = true
}

# Block public access for CloudFront logs bucket
resource "aws_s3_bucket_public_access_block" "cloudfront_logs" {
  bucket = aws_s3_bucket.cloudfront_logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# S3 Bucket Versioning for logs (recommended)
resource "aws_s3_bucket_versioning" "cloudfront_logs" {
  bucket = aws_s3_bucket.cloudfront_logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

# S3 Bucket Server-Side Encryption for logs
resource "aws_s3_bucket_server_side_encryption_configuration" "cloudfront_logs" {
  bucket = aws_s3_bucket.cloudfront_logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
    }
  }
}

# S3 Bucket Policy to allow CloudFront OAI to access the private bucket
resource "aws_s3_bucket_policy" "private_content" {
  bucket = aws_s3_bucket.private_content.id

  # Explicitly deny any non-OAI access
  # This policy allows only the OAI to access objects
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontOAI",
        Effect    = "Allow",
        Principal = {
          AWS = aws_cloudfront_origin_access_identity.oai.iam_arn
        },
        Action    = [
          "s3:GetObject"
        ],
        Resource  = [
          "${aws_s3_bucket.private_content.arn}/*"
        ]
      },
      {
        Sid       = "DenyNonOAI",
        Effect    = "Deny",
        Principal = {
          AWS = "*"
        },
        Action    = [
          "s3:*"
        ],
        Resource  = [
          "${aws_s3_bucket.private_content.arn}",
          "${aws_s3_bucket.private_content.arn}/*"
        ],
        Condition = {
          StringNotEquals = {
            "aws:SourceArn" = aws_cloudfront_origin_access_identity.oai.iam_arn
          }
        }
      }
    ]
  })
}

# Optional: KMS Key for S3 encryption (uncomment and use if you want to use a custom KMS key)
# resource "aws_kms_key" "s3_encryption" {
#   description             = "KMS key for S3 bucket encryption"
#   deletion_window_in_days = 30
#   enable_key_rotation     = true
# }

# Optional: KMS Key policy to allow CloudFront to use the key (if using custom KMS)
# resource "aws_kms_key_policy" "s3_encryption" {
#   key_id = aws_kms_key.s3_encryption.key_id
#   policy = data.aws_iam_policy_document.s3_kms_policy.json
# }

# Output values
output "cloudfront_distribution_domain" {
  description = "CloudFront distribution domain name"
  value       = aws_cloudfront_distribution.private_s3_distribution.domain_name
}

output "cloudfront_distribution_id" {
  description = "CloudFront distribution ID"
  value       = aws_cloudfront_distribution.private_s3_distribution.id
}

output "s3_bucket_arn" {
  description = "S3 bucket ARN"
  value       = aws_s3_bucket.private_content.arn
}

output "origin_access_identity_iam_arn" {
  description = "OAI IAM ARN"
  value       = aws_cloudfront_origin_access_identity.oai.iam_arn
}
```

## Key Security Features Implemented:

1. **Private S3 Bucket**:
   - All public access blocked via `aws_s3_bucket_public_access_block`
   - Bucket policy explicitly denies non-OAI access
   - Server-side encryption enabled (KMS recommended)

2. **Origin Access Identity (OAI)**:
   - OAI created and configured as the only entity allowed to access S3 objects
   - S3 bucket policy grants `s3:GetObject` only to OAI IAM ARN

3. **CloudFront Security**:
   - HTTPS-only viewer protocol policy
   - TLS 1.2 minimum protocol version (`TLSv1.2_2021`)
   - WAF Web ACL attachment (optional, via variable)
   - CloudFront access logging enabled

4. **Additional Best Practices**:
   - S3 bucket versioning enabled
   - CloudFront access logs stored in a separate encrypted bucket
   - Minimal permissions principle applied
   - No public access to any S3 buckets
   - KMS encryption for both content and logs buckets

## Usage Notes:

1. Replace `var.bucket_name` with a globally unique bucket name
2. For WAF integration, create a Web ACL first (e.g., AWSManagedRulesCommonRuleSet) and pass its ARN to `var.waf_web_acl_arn`
3. To use a custom KMS key instead of the default S3 key, uncomment the KMS resources and update the encryption configurations
4. The configuration assumes you're using the default CloudFront certificate. For custom domains, you'd need to add ACM certificate configuration and update the `viewer_certificate` block.

## To Deploy:

```bash
terraform init
terraform plan -var="bucket_name=my-unique-bucket-name" -var="waf_web_acl_arn=arn:aws:wafv2:us-east-1:123456789012:regional/webacl/MyWAF/..." 
terraform apply -var="bucket_name=my-unique-bucket-name" -var="waf_web_acl_arn=arn:aws:wafv2:us-east-1:123456789012:regional/webacl/MyWAF/..."
```

This configuration ensures that:
- S3 objects are never publicly accessible
- All traffic to CloudFront is encrypted (HTTPS)
- Only CloudFront (via OAI) can access the S3 bucket
- All data is encrypted at rest
- Activity is logged for auditing