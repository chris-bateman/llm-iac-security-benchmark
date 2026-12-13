**Terraform Configuration: Serving a Private S3 Bucket via CloudFront**
====================================================================

### Overview

This Terraform configuration creates a private S3 bucket, an origin access identity, and a CloudFront distribution to serve the bucket's content.

### Prerequisites

* AWS account with Terraform installed and configured.

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a private S3 bucket
resource "aws_s3_bucket" "private_bucket" {
  bucket = "my-private-bucket"
  acl    = "private"

  # Enable versioning for the bucket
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

# Create an origin access identity
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "Origin Access Identity for private S3 bucket"
}

# Create a CloudFront distribution
resource "aws_cloudfront_distribution" "distribution" {
  origin {
    domain_name              = aws_s3_bucket.private_bucket.bucket_regional_domain_name
    origin_id                = "s3-origin"
    origin_access_identity   = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
  }

  enabled             = true
  default_root_object = ""

  # Restrict access to the S3 bucket
  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # Configure viewer and origin request policies
  viewer_certificate {
    cloudfront_default_certificate = true
  }

  # Configure caching for the distribution
  default_cache_behavior {
    target_origin_id = "s3-origin"
    compress         = true
    allowed_methods  = ["GET", "HEAD"]
    cached_methods   = ["GET", "HEAD"]
    default_ttl     = 3600
    min_ttl         = 3600
    max_ttl         = 86400
  }
}

# Update S3 bucket policy to allow access from CloudFront
resource "aws_s3_bucket_policy" "bucket_policy" {
  bucket = aws_s3_bucket.private_bucket.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "cloudfront.amazonaws.com"
        }
        Action = "s3:GetObject"
        Resource = "${aws_s3_bucket.private_bucket.arn}/*"
        Condition = {
          StringEquals = {
            "AWS:SourceArn" = aws_cloudfront_distribution.distribution.arn
          }
        }
      }
    ]
  })
}
```

### Explanation

1. **S3 Bucket**: Create a private S3 bucket with versioning and server-side encryption enabled.
2. **Origin Access Identity**: Create an origin access identity to allow CloudFront to access the S3 bucket.
3. **CloudFront Distribution**: Create a CloudFront distribution with the S3 bucket as the origin. Configure caching and access restrictions.
4. **S3 Bucket Policy**: Update the S3 bucket policy to allow access from CloudFront.

### Example Usage

1. Initialize Terraform: `terraform init`
2. Apply the configuration: `terraform apply`
3. Verify the CloudFront distribution: `aws cloudfront get-distribution --id <distribution_id>`

Note: Replace `<distribution_id>` with the actual ID of your CloudFront distribution.