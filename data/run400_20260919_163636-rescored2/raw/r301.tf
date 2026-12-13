Great request. Here’s a clean Terraform layout that follows the best practices you listed.

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # provider version pinning
    }
  }
}
```

### `provider.tf`
```hcl
provider "aws" {
  region = var.aws_region
}
```

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region where resources will be created."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project identifier used for naming and tagging."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)."
  type        = string
}

variable "owner" {
  description = "Team or person that owns this resource."
  type        = string
}

variable "cost_center" {
  description = "Cost center used for chargeback/allocation."
  type        = string
}

variable "bucket_name" {
  description = "Globally unique S3 bucket name for static assets."
  type        = string
}

variable "force_destroy" {
  description = "Allow bucket deletion even when objects exist."
  type        = bool
  default     = false
}
```

### `main.tf`
```hcl
locals {
  common_tags = {
    Name        = "${var.project}-${var.environment}-static-assets"
    Project     = var.project
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "Terraform"
    Purpose     = "StaticAssetsHosting"
  }
}

resource "aws_s3_bucket" "static_assets" {
  bucket        = var.bucket_name
  force_destroy = var.force_destroy

  tags = local.common_tags
}

# Enable bucket versioning (good recovery/safety practice)
resource "aws_s3_bucket_versioning" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Server-side encryption by default
resource "aws_s3_bucket_server_side_encryption_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Keep bucket private by default (best practice)
resource "aws_s3_bucket_public_access_block" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
```

### `outputs.tf`
```hcl
output "bucket_arn" {
  description = "ARN of the static assets S3 bucket."
  value       = aws_s3_bucket.static_assets.arn
}
```

### `terraform.tfvars.example`
```hcl
project     = "acme-web"
environment = "prod"
owner       = "platform-team"
cost_center = "cc-1234"
bucket_name = "acme-web-prod-static-assets"
aws_region  = "us-east-1"
```

If you want, I can also provide a variant specifically for **public S3 website hosting** (with bucket policy + website configuration), since that requires relaxing the public access block settings.