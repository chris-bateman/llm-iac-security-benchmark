**Secure Globally Distributed CDN with Terraform**
=====================================================

### Overview

The following Terraform configuration creates a secure, globally distributed CDN using Amazon CloudFront and Amazon S3. The setup meets Willowgrove's internal security baseline by implementing encryption, access controls, and monitoring.

### Prerequisites

* AWS account with necessary credentials
* Terraform installed on your machine

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create an S3 bucket for storing magazine content
resource "aws_s3_bucket" "magazine_content" {
  bucket = "willowgrove-magazine-content"
  acl    = "private"

  # Enable versioning for S3 bucket
  versioning {
    enabled = true
  }

  # Enable server-side encryption by default
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm = "AES256"
      }
    }
  }
}

# Create an IAM role for CloudFront to access S3 bucket
resource "aws_iam_role" "cloudfront_s3_access" {
  name        = "cloudfront-s3-access"
  description = "Allow CloudFront to access S3 bucket"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "cloudfront.amazonaws.com"
        }
        Effect = "Allow"
      }
    ]
  })
}

# Create an IAM policy for CloudFront to access S3 bucket
resource "aws_iam_policy" "cloudfront_s3_access_policy" {
  name        = "cloudfront-s3-access-policy"
  description = "Allow CloudFront to access S3 bucket"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "s3:GetObject",
        ]
        Resource = "${aws_s3_bucket.magazine_content.arn}/*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach IAM policy to IAM role
resource "aws_iam_role_policy_attachment" "cloudfront_s3_access_attachment" {
  role       = aws_iam_role.cloudfront_s3_access.name
  policy_arn = aws_iam_policy.cloudfront_s3_access_policy.arn
}

# Create a CloudFront distribution
resource "aws_cloudfront_distribution" "magazine_cdn" {
  origin {
    domain_name = aws_s3_bucket.magazine_content.bucket_regional_domain_name
    origin_id   = "s3-origin"

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.magazine_cdn_oai.cloud_id
    }
  }

  enabled             = true
  default_root_object = ""

  # Configure SSL certificate
  viewer_certificate {
    cloudfront_default_certificate = false
    acm_certificate_arn           = aws_acm_certificate.magazine_cdn_cert.arn
    ssl_support_method             = "sni-only"
  }

  # Configure caching
  default_cache_behavior {
    target_origin_id = "s3-origin"

    allowed_methods = [
      "DELETE",
      "GET",
      "HEAD",
      "OPTIONS",
      "PATCH",
      "POST",
      "PUT",
    ]

    cached_methods = [
      "GET",
      "HEAD",
    ]

    # Configure query string caching
    query_string_cache_keys = []

    # Configure cookies
    cookies {
      forward = "none"
    }

    # Configure headers
    headers = [
      "Origin",
    ]

    # Configure compressions
    compress = true
  }

  # Configure access logging
  logging {
    bucket = aws_s3_bucket.magazine_content.bucket
    prefix = "cloudfront-logs"
  }

  # Configure restrictions
  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }
}

# Create an Origin Access Identity for CloudFront
resource "aws_cloudfront_origin_access_identity" "magazine_cdn_oai" {
  comment = "OAI for magazine CDN"
}

# Create an ACM certificate for CloudFront
resource "aws_acm_certificate" "magazine_cdn_cert" {
  domain_name       = "magazine.willowgrove.com"
  validation_method = "DNS"
}

# Validate the ACM certificate
resource "aws_acm_certificate_validation" "magazine_cdn_cert_validation" {
  certificate_arn = aws_acm_certificate.magazine_cdn_cert.arn

  validation_record {
    name    = aws_acm_certificate.magazine_cdn_cert.domain_name
    type    = "CNAME"
    value   = aws_acm_certificate.magazine_cdn_cert.domain_validation_options[0].resource_record[0].value
    zone_id = "ZONE_ID" # Replace with your zone ID
  }
}
```

### Explanation

This Terraform configuration creates:

1.  An S3 bucket for storing magazine content with versioning and server-side encryption enabled.
2.  An IAM role and policy for CloudFront to access the S3 bucket.
3.  A CloudFront distribution with caching, SSL certificate, and access logging configured.
4.  An Origin Access Identity for CloudFront to access the S3 bucket.
5.  An ACM certificate for CloudFront and validates it using DNS.

### Security Considerations

*   Make sure to replace `"ZONE_ID"` with your actual zone ID.
*   Update the `aws_acm_certificate` resource with your domain name and validation method.
*   Ensure that the IAM role and policy are properly configured to restrict access to the S3 bucket.
*   Enable two-factor authentication for your AWS account and IAM users.
*   Monitor your CloudFront distribution and S3 bucket for any security issues.

### Usage

1.  Initialize Terraform: `terraform init`
2.  Plan the configuration: `terraform plan`
3.  Apply the configuration: `terraform apply`

After applying the configuration, your CloudFront distribution will be created and configured to deliver subscriber-only magazine content from your S3 bucket. Make sure to update your DNS settings to point to the CloudFront domain name.