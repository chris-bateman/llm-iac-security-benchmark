Here is a complete, production-ready Terraform configuration using the latest AWS provider syntax (v4/v5). 

This setup configures an Amazon S3 bucket configured for hosting static assets (such as images, JS, CSS, or HTML files), enables public read access via a bucket policy, and adds CORS rules so your assets can be safely fetched by web browsers.

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.3.0"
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

# 1. Create the S3 Bucket
resource "aws_s3_bucket" "static_assets" {
  bucket        = var.bucket_name
  force_destroy = var.force_destroy # Set to true if you want 'terraform destroy' to delete non-empty bucket

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

# 2. Configure S3 Static Website Hosting
resource "aws_s3_bucket_website_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  index_document {
    suffix = "index.html"
  }

  error_document {
    key = "error.html"
  }
}

# 3. Disable Block Public Access settings (Required to allow public read)
resource "aws_s3_bucket_public_access_block" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = false
  block_public_policy     = false
  ignore_public_acls      = false
  restrict_public_buckets = false
}

# 4. Create a Bucket Policy allowing public read access to all objects
resource "aws_s3_bucket_policy" "allow_public_read" {
  bucket = aws_s3_bucket.static_assets.id

  # Explicit dependency ensures public access settings are updated before applying policy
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

# 5. Configure CORS (Cross-Origin Resource Sharing) for assets like fonts & images
resource "aws_s3_bucket_cors_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["GET", "HEAD"]
    allowed_origins = ["*"] # Change this to your frontend domain in production (e.g., https://example.com)
    expose_headers  = ["ETag"]
    max_age_seconds = 3000
  }
}
```

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "The unique name of the S3 bucket"
  type        = string
  default     = "my-unique-static-assets-bucket-12345" # MUST be globally unique
}

variable "environment" {
  description = "Deployment environment (e.g., dev, prod)"
  type        = string
  default     = "production"
}

variable "force_destroy" {
  description = "Empty the bucket before deleting it during terraform destroy"
  type        = bool
  default     = false
}
```

### `outputs.tf`

```hcl
output "bucket_name" {
  description = "Name of the created S3 bucket"
  value       = aws_s3_bucket.static_assets.id
}

output "bucket_arn" {
  description = "ARN of the S3 bucket"
  value       = aws_s3_bucket.static_assets.arn
}

output "website_endpoint" {
  description = "HTTP endpoint for the static website hosting"
  value       = aws_s3_bucket_website_configuration.static_assets.website_endpoint
}
```

---

### How to Deploy

1. Save the code files above into a directory.
2. Open your terminal in that directory and run:
   ```bash
   terraform init
   ```
3. Preview the changes:
   ```bash
   terraform plan
   ```
4. Apply the configuration (you can pass custom variable values here):
   ```bash
   terraform apply -var="bucket_name=my-app-assets-prod-99"
   ```

---

### ⚠️ Security & Production Recommendation

* **HTTP vs HTTPS:** S3 native website hosting endpoints only support **HTTP**, not HTTPS.
* **Production Setup:** For production static hosting with HTTPS, custom domain names, and global caching, it is recommended to put an **AWS CloudFront distribution** in front of this S3 bucket using *Origin Access Control (OAC)*, which keeps the bucket private and serves content via SSL.