Here's a Terraform configuration that provisions an S3 bucket for static asset hosting, following infrastructure best practices:

```hcl
# Pin the AWS provider version for stability and reproducibility
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# Configure the AWS provider
provider "aws" {
  region = var.aws_region
}

# Input variable for bucket name (with validation)
variable "bucket_name" {
  description = "Name of the S3 bucket for static assets. Must be globally unique."
  type        = string
  default     = "my-static-assets-bucket"

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "Bucket name must be 3-63 characters, lowercase, use only letters, numbers, hyphens, and dots, and cannot start or end with a hyphen or dot."
  }
}

# Input variable for AWS region
variable "aws_region" {
  description = "AWS region for the S3 bucket"
  type        = string
  default     = "us-east-1"
}

# S3 bucket for static assets
resource "aws_s3_bucket" "static_assets" {
  bucket = var.bucket_name

  tags = {
    Name        = "${var.bucket_name}-static-assets"
    Environment = var.environment
    Owner       = var.owner
    Service     = "static-assets-hosting"
    ManagedBy   = "Terraform"
  }
}

# Enable versioning for data protection
resource "aws_s3_bucket_versioning" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Enable server access logging (optional but recommended)
resource "aws_s3_bucket_server_side_encryption_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Block public access (configure based on your access requirements)
resource "aws_s3_bucket_public_access_block" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Output the bucket ARN
output "bucket_arn" {
  description = "ARN of the S3 bucket for static assets"
  value       = aws_s3_bucket.static_assets.arn
}

# Optional: Output bucket domain name
output "bucket_domain_name" {
  description = "Domain name of the S3 bucket"
  value       = aws_s3_bucket.static_assets.bucket_domain_name
}

# Optional: Output bucket ID (name)
output "bucket_id" {
  description = "Name (ID) of the S3 bucket"
  value       = aws_s3_bucket.static_assets.id
}

# Input variable for environment (for tagging)
variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

# Input variable for owner (for cost allocation)
variable "owner" {
  description = "Owner of the resource (e.g., team name or email)"
  type        = string
  default     = "platform-team"
}
```

### Key Features & Best Practices Implemented:

1. **Version Pinning**: AWS provider pinned to `~> 5.0` for stability and reproducibility.

2. **Input Variables**:
   - `bucket_name`: Configurable with validation for S3 naming rules.
   - `aws_region`: Allows region selection.
   - `environment` & `owner`: For tagging and cost allocation.

3. **Resource Naming**: Consistent naming (`aws_s3_bucket.static_assets`) and descriptive tags.

4. **Tagging for Cost Allocation & Ownership**:
   - `Name`, `Environment`, `Owner`, `Service`, `ManagedBy`
   - Enables cost tracking in AWS Cost Explorer and ownership identification.

5. **Security Best Practices**:
   - Versioning enabled for data protection.
   - Server-side encryption enabled (AES-256).
   - Public access blocked by default (can be adjusted as needed).
   - *Note*: For static site hosting, you may later need to add a bucket policy to allow public read access for objects (e.g., `s3:GetObject`), but this is intentionally omitted here to follow least-privilege principles by default.

6. **Outputs**:
   - `bucket_arn`: Primary output for referencing in other modules.
   - `bucket_domain_name` & `bucket_id`: Useful for debugging and integration.

### To Use:
1. Save as `main.tf`.
2. Optionally override variables via `terraform.tfvars` or CLI:
   ```bash
   terraform apply -var="bucket_name=my-unique-bucket-123" \
                   -var="environment=prod" \
                   -var="owner=frontend-team@example.com"
   ```
3. For public static site hosting, you would add a bucket policy (e.g., using `aws_s3_bucket_policy`) to allow `s3:GetObject` for all principals — but only if required and after considering security implications.

Let me know if you'd like to include the bucket policy for public read access or integration with CloudFront/Route 53.