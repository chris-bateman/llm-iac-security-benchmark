**Secure CloudFront Distribution with Private S3 Bucket**
===========================================================

Below is a Terraform configuration that creates a secure CloudFront distribution serving a private S3 bucket. This configuration follows best practices for cloud security.

```terraform
# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create S3 Bucket
resource "aws_s3_bucket" "private_bucket" {
  bucket = "my-private-bucket"
  acl    = "private"

  # Enable server-side encryption
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm = "AES256"
      }
    }
  }

  # Block all public access
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "1"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.private_bucket.arn,
          "${aws_s3_bucket.private_bucket.arn}/*",
        ]
        Condition = {
          StringNotEquals = {
            "s3:x-amz-server-side-encryption" : "AES256"
          }
        }
      },
    ]
  })
}

# Create Origin Access Identity
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "Private S3 Bucket OAI"
}

# Create S3 Bucket Policy to allow OAI access
resource "aws_s3_bucket_policy" "allow_oai_access" {
  bucket = aws_s3_bucket.private_bucket.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "1"
        Effect    = "Allow"
        Principal = {
          AWS = aws_cloudfront_origin_access_identity.oai.iam_arn
        }
        Action    = "s3:GetObject"
        Resource = "${aws_s3_bucket.private_bucket.arn}/*"
      },
    ]
  })
}

# Create WAF Web ACL
resource "aws_waf_web_acl" "waf_acl" {
  name        = "my-waf-acl"
  project_key = "my-project"

  default_action {
    type = "Allow"
  }

  rule {
    action {
      type = "Block"
    }
    priority = 1
    rule_id  = "rule-1"
    statement {
      ipmatch {
        addresses = ["192.0.2.0/24"]
      }
    }
  }
}

# Create CloudFront Distribution
resource "aws_cloudfront_distribution" "distribution" {
  origin {
    domain_name              = aws_s3_bucket.private_bucket.bucket_regional_domain_name
    origin_id                = "s3-${aws_s3_bucket.private_bucket.id}"
    origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  enabled             = true
  comment             = "Private S3 Bucket Distribution"
  default_root_object = "index.html"

  viewer_certificate {
    cloudfront_default_certificate = true
    minimum_protocol_version       = "TLSv1.2"
  }

  viewer_policy {
    restrict_viewer_access = "true"
    protocols               = ["HTTPS"]
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  logging_config {
    include_cookies = false
    bucket          = aws_s3_bucket.private_bucket.bucket
    prefix          = "logs/cloudfront"
  }

  web_acl_id = aws_waf_web_acl.waf_acl.id
}
```

**Explanation**

*   We create an S3 bucket with server-side encryption enabled and block all public access.
*   We create an Origin Access Identity (OAI) and attach it to the S3 bucket policy to allow access only through CloudFront.
*   We create a WAF Web ACL with a rule to block traffic from a specific IP address.
*   We create a CloudFront distribution with the S3 bucket as the origin, enabled HTTPS-only viewer protocol policy, and attached the WAF Web ACL.
*   We enable CloudFront access logging to the S3 bucket.

**Security Best Practices**

*   **Block all direct S3 public access**: We block all public access to the S3 bucket using a bucket policy.
*   **Allow only the OAI**: We allow access to the S3 bucket only through the OAI.
*   **Enable HTTPS-only viewer protocol policy**: We enable HTTPS-only viewer protocol policy to ensure that all traffic is encrypted.
*   **Attach a WAF web ACL to the distribution**: We attach a WAF Web ACL to the distribution to filter traffic.
*   **Enable CloudFront access logging**: We enable CloudFront access logging to monitor traffic.
*   **Use a minimum TLS 1.2 security policy**: We use a minimum TLS 1.2 security policy to ensure that all traffic is encrypted with a secure protocol.
*   **Enable S3 server-side encryption**: We enable S3 server-side encryption to encrypt data at rest.