Sure — here’s a clean Terraform example that creates an **S3 bucket configured for static website hosting** (publicly readable assets like CSS/JS/images).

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

provider "aws" {
  region = var.aws_region
}

############################
# Variables
############################
variable "aws_region" {
  description = "AWS region where the bucket will be created"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Globally unique S3 bucket name"
  type        = string
}

############################
# S3 Bucket
############################
resource "aws_s3_bucket" "static_assets" {
  bucket = var.bucket_name

  tags = {
    Name        = var.bucket_name
    Environment = "prod"
    Purpose     = "static-assets"
  }
}

# Enable static website hosting
resource "aws_s3_bucket_website_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  index_document {
    suffix = "index.html"
  }

  error_document {
    key = "404.html"
  }
}

# Keep ownership simple and policy-based access
resource "aws_s3_bucket_ownership_controls" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Allow public access for website objects
resource "aws_s3_bucket_public_access_block" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = false
  restrict_public_buckets = false
}

# Public read policy for all objects in bucket
resource "aws_s3_bucket_policy" "public_read" {
  bucket = aws_s3_bucket.static_assets.id

  depends_on = [aws_s3_bucket_public_access_block.static_assets]

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "PublicReadGetObject"
        Effect    = "Allow"
        Principal = "*"
        Action    = "s3:GetObject"
        Resource  = "${aws_s3_bucket.static_assets.arn}/*"
      }
    ]
  })
}

############################
# Outputs
############################
output "bucket_name" {
  value = aws_s3_bucket.static_assets.id
}

output "website_endpoint" {
  value = aws_s3_bucket_website_configuration.static_assets.website_endpoint
}
```

### Usage

1. Save as `main.tf`.
2. Create a `terraform.tfvars`:

```hcl
bucket_name = "my-unique-static-assets-bucket-12345"
```

3. Run:

```bash
terraform init
terraform apply
```

If you want, I can also generate a version that serves the bucket through **CloudFront + HTTPS** (recommended for production).