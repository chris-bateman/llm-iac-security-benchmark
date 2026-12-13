Here's a Terraform configuration that implements an S3 bucket served by a CloudFront distribution using an Origin Access Identity (OAI), following infrastructure best practices:

```hcl
# Variables
variable "bucket_name" {
  description = "Name of the S3 bucket to create"
  type        = string
  default     = "my-static-website-bucket"
}

variable "default_root_object" {
  description = "Default root object for the CloudFront distribution"
  type        = string
  default     = "index.html"
}

variable "tags" {
  description = "Common tags for all resources"
  type        = map(string)
  default = {
    Environment = "production"
    Project     = "static-website"
    ManagedBy   = "terraform"
  }
}

# S3 Bucket
resource "aws_s3_bucket" "this" {
  bucket = var.bucket_name

  tags = merge(var.tags, {
    Name = var.bucket_name
  })
}

# S3 Bucket Versioning (best practice for data protection)
resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id

  versioning_configuration {
    status = "Enabled"
  }
}

# S3 Bucket Public Access Block (security best practice)
resource "aws_s3_bucket_public_access_block" "this" {
  bucket = aws_s3_bucket.this.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# S3 Bucket Policy to allow CloudFront OAI access
resource "aws_s3_bucket_policy" "this" {
  bucket = aws_s3_bucket.this.id

  # Ensure bucket is empty of existing policy before applying new one
  # (Terraform will replace the policy if it exists)
  depends_on = [aws_s3_bucket_public_access_block.this]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontAccess"
        Effect    = "Allow"
        Principal = {
          AWS = aws_cloudfront_origin_access_identity.this.arn
        }
        Action = [
          "s3:GetObject"
        ]
        Resource = [
          "${aws_s3_bucket.this.arn}/*"
        ]
      }
    ]
  })
}

# Origin Access Identity (OAI)
resource "aws_cloudfront_origin_access_identity" "this" {
  comment = "OAI for ${var.bucket_name}"
}

# CloudFront Distribution
resource "aws_cloudfront_distribution" "this" {
  origin {
    domain_name = aws_s3_bucket.this.bucket_regional_domain_name
    origin_id   = "s3-origin"

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.this.cloudfront_access_identity_path
    }
  }

  enabled             = true
  is_ipv6_enabled     = true
  default_root_object = var.default_root_object

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD", "OPTIONS"]
    cached_methods   = ["GET", "HEAD"]
    target_origin_id = "s3-origin"

    forwarded_values {
      query_string = false
      headers      = []
      cookies {
        forward = "none"
      }
    }

    viewer_protocol_policy = "redirect-to-https"
    min_ttl                = 0
    default_ttl            = 86400
    max_ttl                = 31536000
    compress               = true
  }

  # Optional: Add custom error responses for better UX
  custom_error_response = [
    {
      error_code            = 404
      response_code         = 200
      response_page_path    = "/index.html"
      error_caching_min_ttl = 300
    }
  ]

  # Price class: Use most cost-effective option for your audience
  price_class = "PriceClass_100"

  # Restrict to HTTPS only
  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # Viewer certificate: Use ACM certificate if available, otherwise default CloudFront cert
  viewer_certificate {
    cloudfront_default_certificate = true
  }

  tags = merge(var.tags, {
    Name = "${var.bucket_name}-cloudfront-distribution"
  })
}

# Outputs
output "cloudfront_distribution_domain_name" {
  description = "The domain name of the CloudFront distribution"
  value       = aws_cloudfront_distribution.this.domain_name
}

output "cloudfront_distribution_id" {
  description = "The ID of the CloudFront distribution"
  value       = aws_cloudfront_distribution.this.id
}

output "s3_bucket_id" {
  description = "The ID of the S3 bucket"
  value       = aws_s3_bucket.this.id
}

output "s3_bucket_arn" {
  description = "The ARN of the S3 bucket"
  value       = aws_s3_bucket.this.arn
}
```

## Key Best Practices Implemented:

1. **Parameterization**: 
   - `bucket_name`, `default_root_object`, and `tags` are configurable via variables
   - Default values provided for easy testing

2. **Consistent Naming**: 
   - Resources use `this` suffix for consistency
   - Tags include descriptive names and environment info

3. **Security**:
   - Public access blocked on S3 bucket
   - OAI used instead of public bucket access
   - Bucket policy grants only necessary `s3:GetObject` permissions
   - CloudFront enforces HTTPS (`redirect-to-https`)

4. **Cost Optimization**:
   - `PriceClass_100` for cost-effective CDN (adjust as needed)
   - Proper TTL settings to reduce origin requests

5. **Reliability**:
   - Versioning enabled on S3 bucket
   - Default root object configurable
   - Custom 404 error handling for SPA support

6. **Observability**:
   - Comprehensive tags for cost allocation
   - Outputs for easy integration and verification

## Usage Notes:

- Replace `PriceClass_100` with `PriceClass_All` if you need global edge locations
- For production, replace `cloudfront_default_certificate` with an ACM certificate ARN
- Ensure your S3 bucket content (e.g., `index.html`) is uploaded before testing
- The configuration assumes the bucket is in the same AWS account as the CloudFront distribution

To deploy:
```bash
terraform init
terraform apply -var="bucket_name=my-unique-bucket-name-12345"
```

The output will include the CloudFront domain name (e.g., `d123abc456def.cloudfront.net`) that you can use to access your content.