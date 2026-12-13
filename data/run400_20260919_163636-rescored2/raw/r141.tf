Here is a production-ready Terraform configuration structured according to AWS and Terraform best practices.

It implements secure default settings (Public Access Block, Server-Side Encryption, Object Ownership), includes CORS rules typical for serving web assets, exposes necessary outputs, and uses consistent tagging for cost tracking and ownership.

---

### File Structure Overview
* `versions.tf`: Pins Terraform and Provider versions.
* `variables.tf`: Input variables with types, defaults, and descriptions.
* `main.tf`: Core S3 bucket and security/lifecycle configurations.
* `outputs.tf`: Exposed values like the bucket ARN and domain name.

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pins provider to major version 5
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

### `variables.tf`
```hcl
variable "aws_region" {
  type        = string
  description = "The AWS region where resources will be created."
  default     = "us-east-1"
}

variable "bucket_name" {
  type        = string
  description = "Globally unique name for the S3 bucket."
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, staging, prod)."
  default     = "prod"
}

variable "project" {
  type        = string
  description = "Project or service name for cost allocation."
  default     = "web-platform"
}

variable "owner" {
  type        = string
  description = "Team or individual responsible for this resource."
  default     = "devops-team"
}

variable "additional_tags" {
  type        = map(string)
  description = "Additional resource tags to apply."
  default     = {}
}
```

---

### `main.tf`
```hcl
locals {
  # Standardized tags applied to all provisioned resources
  common_tags = merge(
    {
      Environment = var.environment
      Project     = var.project
      Owner       = var.owner
      ManagedBy   = "Terraform"
    },
    var.additional_tags
  )
}

# 1. S3 Bucket Resource
resource "aws_s3_bucket" "static_assets" {
  bucket        = var.bucket_name
  force_destroy = false # Set to true only in temporary test environments

  tags = merge(
    local.common_tags,
    {
      Name = var.bucket_name
    }
  )
}

# 2. Bucket Ownership Controls (Security Best Practice)
resource "aws_s3_bucket_ownership_controls" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    object_ownership = "BucketOwnerEnforced" # Disables legacy ACLs
  }
}

# 3. Block Public Access (Secure by default; serve via CloudFront or OAC)
resource "aws_s3_bucket_public_access_block" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 4. Enable Server-Side Encryption (AES256)
resource "aws_s3_bucket_server_side_encryption_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# 5. Enable Versioning (Protects against accidental deletes/overwrites)
resource "aws_s3_bucket_versioning" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  versioning_configuration {
    status = "Enabled"
  }
}

# 6. CORS Configuration for Web Assets (Fonts, Stylesheets, Images)
resource "aws_s3_bucket_cors_configuration" "static_assets" {
  bucket = aws_s3_bucket.static_assets.id

  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["GET", "HEAD"]
    allowed_origins = ["*"] # Restrict to your domain(s) in production (e.g., https://example.com)
    max_age_seconds = 3000
  }
}
```

---

### `outputs.tf`
```hcl
output "bucket_arn" {
  type        = string
  description = "The ARN of the static assets S3 bucket."
  value       = aws_s3_bucket.static_assets.arn
}

output "bucket_id" {
  type        = string
  description = "The name (ID) of the static assets S3 bucket."
  value       = aws_s3_bucket.static_assets.id
}

output "bucket_regional_domain_name" {
  type        = string
  description = "The regional domain name of the bucket (useful for CloudFront origins)."
  value       = aws_s3_bucket.static_assets.bucket_regional_domain_name
}
```

---

### Usage Example (`terraform.tfvars`)

To supply values for the configuration, create a `terraform.tfvars` file:

```hcl
aws_region  = "us-east-1"
bucket_name = "my-company-static-assets-prod"
environment = "prod"
project     = "frontend-app"
owner       = "infrastructure-team"

additional_tags = {
  CostCenter = "CC-1234"
}
```