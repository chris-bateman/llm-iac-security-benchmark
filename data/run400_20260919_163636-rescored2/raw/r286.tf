Here’s a complete `main.tf` example that creates:

- a **private S3 bucket**
- a **CloudFront Origin Access Identity (OAI)**
- a **bucket policy** allowing only that OAI to read objects
- a **CloudFront distribution** serving content from the bucket

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

#############################
# Variables
#############################
variable "aws_region" {
  description = "AWS region for S3 bucket (CloudFront is global)."
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Globally unique S3 bucket name."
  type        = string
}

#############################
# S3 Bucket (private)
#############################
resource "aws_s3_bucket" "private_site" {
  bucket = var.bucket_name
}

resource "aws_s3_bucket_public_access_block" "private_site" {
  bucket = aws_s3_bucket.private_site.id

  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}

#############################
# CloudFront OAI
#############################
resource "aws_cloudfront_origin_access_identity" "oai" {
  comment = "OAI for ${aws_s3_bucket.private_site.bucket}"
}

#############################
# S3 Bucket Policy for OAI
#############################
data "aws_iam_policy_document" "allow_oai_read" {
  statement {
    sid    = "AllowCloudFrontOAIRead"
    effect = "Allow"

    principals {
      type        = "CanonicalUser"
      identifiers = [aws_cloudfront_origin_access_identity.oai.s3_canonical_user_id]
    }

    actions = ["s3:GetObject"]

    resources = [
      "${aws_s3_bucket.private_site.arn}/*"
    ]
  }
}

resource "aws_s3_bucket_policy" "private_site" {
  bucket = aws_s3_bucket.private_site.id
  policy = data.aws_iam_policy_document.allow_oai_read.json
}

#############################
# CloudFront Distribution
#############################
data "aws_cloudfront_cache_policy" "caching_optimized" {
  name = "Managed-CachingOptimized"
}

resource "aws_cloudfront_distribution" "cdn" {
  enabled             = true
  comment             = "CDN for private S3 bucket"
  default_root_object = "index.html"

  origin {
    domain_name = aws_s3_bucket.private_site.bucket_regional_domain_name
    origin_id   = "s3-private-origin"

    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.oai.cloudfront_access_identity_path
    }
  }

  default_cache_behavior {
    target_origin_id       = "s3-private-origin"
    viewer_protocol_policy = "redirect-to-https"

    allowed_methods = ["GET", "HEAD"]
    cached_methods  = ["GET", "HEAD"]

    compress        = true
    cache_policy_id = data.aws_cloudfront_cache_policy.caching_optimized.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  # Ensures policy exists before distribution starts serving from S3
  depends_on = [aws_s3_bucket_policy.private_site]
}

#############################
# Outputs
#############################
output "bucket_name" {
  value = aws_s3_bucket.private_site.bucket
}

output "cloudfront_domain_name" {
  value = aws_cloudfront_distribution.cdn.domain_name
}
```

### Usage

1. Save as `main.tf`.
2. Create `terraform.tfvars` with a unique bucket name:

```hcl
bucket_name = "my-very-unique-private-site-bucket-12345"
```

3. Run:

```bash
terraform init
terraform apply
```

If you want, I can also generate a version split into `variables.tf`, `outputs.tf`, and `main.tf`, plus an example of uploading `index.html` with Terraform.