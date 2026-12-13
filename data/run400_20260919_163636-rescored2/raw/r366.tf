Here's a complete Terraform configuration that creates a private S3 bucket served via CloudFront using an Origin Access Identity (OAI). This setup ensures the bucket is not publicly accessible and can only be accessed through the CloudFront distribution.

```hcl
# Provider configuration
provider "aws" {
  region = "us-east-1"
}

# 1. S3 Bucket for static website content (private)
resource "aws_s3_bucket" "private_bucket" {
  bucket = "my-private-bucket-example"
  force_destroy = true
}

# 2. Block all public access to the bucket
resource "aws_s3_bucket_public_access_block" "private_bucket_public_access" {
  bucket = aws_s3_bucket.private_bucket.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 3. Origin Access Identity (OAI) for CloudFront
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for private S3 bucket access"
}

# 4. S3 Bucket Policy to allow CloudFront OAI to access objects
resource "aws_s3_bucket_policy" "private_bucket_policy" {
  bucket = aws_s3_bucket.private_bucket.id

  # Note: The policy must be written as JSON string
  # This allows the OAI to perform s3:GetObject on all objects
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontServicePrincipalReadOnly"
        Effect    = "Allow"
        Principal = {
          AWS = "arn:aws:iam::cloudfront:user/CloudFront Origin Access Identity ${aws_cloudfront_origin_access_identity.oai.id}"
        }
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.private_bucket.arn}/*"
      }
    ]
  })
}

# 5. Upload sample content to the bucket (optional, for testing)
resource "aws_s3_object" "index_html" {
  bucket       = aws_s3_bucket.private_bucket.id
  key          = "index.html"
  source       = "index.html" # Ensure this file exists locally
  content_type = "text/html"
  # Note: For production, use content_base64 or content instead of source
}

# 6. CloudFront Distribution
resource "aws_cloudfront_distribution" "private_cdn" {
  origin {
    domain_name = aws_s3_bucket.private_bucket.bucket_regional_domain_name
    origin_id   = "s3-private-bucket"

    # Use OAI to access the S3 bucket
    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = "index.html"

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "s3-private-bucket"

    forwarded_values {
      query_string = false
      headers      = []
      cookies {
        forward = "none"
      }
    }

    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 0
    default_ttl            = 3600
    max_ttl                = 86400
  }

  # Optional: Add custom error responses
  custom_error_response = [
    {
      error_code            = 404
      response_code         = 200
      response_page_path    = "/index.html"
      error_caching_min_ttl = 300
    }
  ]

  # Price class: Use all edge locations (or adjust as needed)
  price_class = "PriceClass_All"

  # SSL Certificate (optional - for custom domain)
  # For default CloudFront domain (e.g., d123.cloudfront.net), SSL is handled automatically
  # For custom domain, uncomment and configure:
  # aliases = ["example.com"]
  # viewer_certificate {
  #   acm_certificate_arn      = "arn:aws:acm:us-east-1:123456789012:certificate/xxxxx"
  #   ssl_support_method       = "sni-only"
  #   minimum_protocol_version = "TLSv1.2_2019"
  # }

  # Restrict distribution to specific geographic regions (optional)
  # restrictions {
  #   geo_restriction {
  #     restriction_type = "whitelist"
  #     locations        = ["US", "CA", "GB"]
  #   }
  # }

  tags = {
    Name        = "Private S3 CloudFront Distribution"
    Environment = "production"
  }
}

# Outputs (optional)
output "cloudfront_domain_name" {
  description = "The domain name of the CloudFront distribution"
  value       = aws_cloudfront_distribution.private_cdn.domain_name
}

output "cloudfront_distribution_id" {
  description = "The ID of the CloudFront distribution"
  value       = aws_cloudfront_distribution.private_cdn.id
}

output "s3_bucket_name" {
  description = "The name of the private S3 bucket"
  value       = aws_s3_bucket.private_bucket.id
}
```

### Key Security Features:
1. **Private S3 Bucket**: Public access is blocked via `aws_s3_bucket_public_access_block`.
2. **Origin Access Identity (OAI)**: CloudFront uses an OAI to access the bucket instead of public URLs.
3. **Bucket Policy**: Explicitly grants `s3:GetObject` only to the OAI, denying all other access.
4. **HTTPS Enforcement**: `viewer_protocol_policy = "redirect-to-https"` ensures encrypted connections.

### Important Notes:
- **OAI vs OAC**: This uses OAI (Origin Access Identity), which is the traditional method. For new deployments, consider **OAC (Origin Access Control)** (introduced in 2022) which uses IAM roles instead of S3 bucket policies. OAC is more secure and recommended for new resources, but OAI is still widely used and supported.
- **Index.html**: Ensure the `index.html` file exists in your working directory, or replace the `source` with `content` or `content_base64`.
- **Bucket Region**: S3 buckets must be in the same region as the CloudFront distribution's origin configuration (or use `bucket_regional_domain_name` as shown).
- **Invalidations**: For cache invalidations, add `aws_cloudfront_invalidation` resources as needed.

### To deploy:
1. Save the code to `main.tf`
2. Run:
   ```bash
   terraform init
   terraform plan
   terraform apply
   ```
3. Upload your content (e.g., `index.html`) to the bucket (Terraform handles this via `aws_s3_object` if the file exists locally).

This configuration ensures your S3 content is **private** and only accessible via the CloudFront distribution.