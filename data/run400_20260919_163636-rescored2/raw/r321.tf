Here's a Terraform configuration that provisions an S3 bucket optimized for hosting static assets (e.g., for a website or frontend app). It includes best practices like versioning, encryption, public read access (for assets), and proper bucket policies.

```hcl
# main.tf

# Create an S3 bucket for static assets
resource "aws_s3_bucket" "static_assets" {
  bucket = "my-static-assets-bucket-${random_string.suffix.result}"

  tags = {
    Name        = "Static Assets Bucket"
    Environment = var.environment
    Purpose     = "Host static frontend assets (images, CSS, JS)"
  }
}

# Add a random suffix to ensure bucket name uniqueness (S3 bucket names must be globally unique)
resource "random_string" "suffix" {
  length  = 8
  special = false
  upper   = false
}

# Enable versioning for data protection
resource "aws_s3_bucket_versioning" "static_assets_versioning" {
  bucket = aws_s3_bucket.static_assets.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Enable server-side encryption by default
resource "aws_s3_bucket_server_side_encryption_configuration" "static_assets_encryption" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Configure public access block to allow controlled public read access
# (We'll explicitly allow public read via bucket policy below)
resource "aws_s3_bucket_public_access_block" "static_assets_public_access" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = true
  block_public_policy     = false  # Allow bucket policy to grant public access
  ignore_public_acls      = true
  restrict_public_buckets = false
}

# Bucket policy to allow public read access to objects (required for static website hosting)
resource "aws_s3_bucket_policy" "static_assets_policy" {
  bucket = aws_s3_bucket.static_assets.id

  # Note: This policy allows public read access to all objects in the bucket.
  # Adjust as needed for security (e.g., restrict via Principal if using CloudFront).
  dynamic "statement" {
    for_each = [1]
    content {
      sid       = "PublicReadGetObject"
      effect    = "Allow"
      actions   = ["s3:GetObject"]
      resources = ["${aws_s3_bucket.static_assets.arn}/*"]

      principals {
        type        = "AWS"
        identifiers = ["*"]
      }
    }
  }
}

# Optional: Enable static website hosting (if you want direct S3 website endpoint)
resource "aws_s3_bucket_website_configuration" "static_assets_website" {
  bucket = aws_s3_bucket.static_assets.id

  index_document {
    suffix = "index.html"
  }

  error_document {
    key = "error.html"
  }

  # Optional: Redirect all requests to index.html (for SPA routing)
  # routing_rules = jsonencode([
  #   {
  #     Condition = {
  #       KeyPrefixEquals = ""
  #     }
  #     Redirect = {
  #       ReplaceKeyPrefixWith = "index.html"
  #     }
  #   }
  # ])
}

# Optional: Output the bucket domain name (website endpoint)
output "bucket_website_endpoint" {
  description = "The website endpoint URL for the S3 bucket"
  value       = aws_s3_bucket_website_configuration.static_assets_website.website_endpoint
}

# Optional: Output the bucket ARN
output "bucket_arn" {
  description = "The ARN of the S3 bucket"
  value       = aws_s3_bucket.static_assets.arn
}

# Optional: Output the bucket name
output "bucket_name" {
  description = "The name of the S3 bucket"
  value       = aws_s3_bucket.static_assets.id
}
```

### Key Features & Best Practices:
- ✅ **Globally Unique Bucket Name**: Uses `random_string` to avoid naming conflicts.
- ✅ **Versioning**: Enabled for data recovery and rollback.
- ✅ **Encryption**: AES256 server-side encryption by default.
- ✅ **Public Access Control**: Uses `block_public_acls` but allows bucket policy for controlled public read.
- ✅ **Bucket Policy**: Explicitly grants `s3:GetObject` for public read (required for direct hosting).
- ✅ **Website Configuration**: Enables static website hosting (optional — you can skip this if using CloudFront).
- ✅ **Outputs**: Provides endpoints and ARNs for integration.

### Usage Notes:
1. **Replace** `my-static-assets-bucket` with a unique prefix (e.g., your company/project name).
2. **For production**, consider:
   - Using **CloudFront** in front of S3 for better performance, security, and HTTPS.
   - Restricting the bucket policy to CloudFront’s OAI (Origin Access Identity) instead of `*`.
   - Adding CORS configuration if serving assets from a different origin.
   - Enabling access logging for audit trails.

### Example: With CloudFront (Optional Add-on)
If you plan to use CloudFront, replace the public bucket policy with an OAI-based policy and add a `aws_cloudfront_origin_access_identity` resource.

Let me know if you'd like the CloudFront-integrated version!