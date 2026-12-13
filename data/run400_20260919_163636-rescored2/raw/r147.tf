Here is a production-ready Terraform configuration structured according to AWS and Terraform best practices.

### Configuration (`main.tf`)

```hcl
# ==============================================================================
# Terraform & Provider Configuration
# ==============================================================================
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pinning provider version to major version 5
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ==============================================================================
# Variables
# ==============================================================================
variable "aws_region" {
  type        = string
  description = "The AWS region where resources will be deployed."
  default     = "us-east-1"
}

variable "s3_bucket_name" {
  type        = string
  description = "The name of the S3 bucket to grant read access to."
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, staging, prod)."
  default     = "prod"
}

variable "owner" {
  type        = string
  description = "Owner or team responsible for this resource."
  default     = "platform-team"
}

# ==============================================================================
# Local Values (Naming & Tagging Standards)
# ==============================================================================
locals {
  name_prefix = "s3-reader"

  # Centralized tagging standard
  common_tags = {
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
    TargetBucket = var.s3_bucket_name
  }
}

# ==============================================================================
# IAM Data Sources & Policies
# ==============================================================================

# 1. Define the Trust Policy (Allows AWS services like EC2 to assume this role)
data "aws_iam_policy_document" "assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"] # Change to ecs-tasks, lambda, etc. as needed
    }
  }
}

# 2. Define the S3 Read-Only Access Policy Document
data "aws_iam_policy_document" "s3_read_access" {
  # Bucket-level permissions
  statement {
    sid    = "AllowBucketListing"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation"
    ]
    resources = [
      "arn:aws:s3:::${var.s3_bucket_name}"
    ]
  }

  # Object-level permissions
  statement {
    sid    = "AllowObjectRead"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]
    resources = [
      "arn:aws:s3:::${var.s3_bucket_name}/*"
    ]
  }
}

# ==============================================================================
# IAM Resources
# ==============================================================================

# Create the Managed Policy
resource "aws_iam_policy" "s3_read_policy" {
  name        = "${local.name_prefix}-${var.s3_bucket_name}-read-policy"
  description = "Grants read-only permissions to the S3 bucket: ${var.s3_bucket_name}"
  policy      = data.aws_iam_policy_document.s3_read_access.json

  tags = local.common_tags
}

# Create the IAM Role
resource "aws_iam_role" "s3_read_role" {
  name               = "${local.name_prefix}-${var.s3_bucket_name}-role"
  description        = "IAM role dedicated to reading objects from S3 bucket: ${var.s3_bucket_name}"
  assume_role_policy = data.aws_iam_policy_document.assume_role.json

  tags = local.common_tags
}

# Attach the Policy to the Role
resource "aws_iam_role_policy_attachment" "s3_read_attachment" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}

# ==============================================================================
# Outputs
# ==============================================================================
output "iam_role_arn" {
  description = "The Amazon Resource Name (ARN) of the created IAM role."
  value       = aws_iam_role.s3_read_role.arn
}

output "iam_role_name" {
  description = "The name of the created IAM role."
  value       = aws_iam_role.s3_read_role.name
}
```

---

### Key Features Applied

1. **Explicit Version Pinning**: Pinned the `hashicorp/aws` provider to `~> 5.0` to avoid unexpected breaking changes in future major releases.
2. **Principle of Least Privilege**: 
   * Restricts actions to `s3:ListBucket`, `s3:GetBucketLocation`, `s3:GetObject`, and `s3:GetObjectVersion`.
   * Scope is limited specifically to `arn:aws:s3:::<bucket-name>` and `arn:aws:s3:::<bucket-name>/*`.
3. **Dynamic Data Documents**: Uses `aws_iam_policy_document` to build JSON policies safely, avoiding syntax errors from raw JSON string templating.
4. **Standardized Tags**: Centralized metadata tags via `locals` (e.g., `ManagedBy`, `Owner`, `Environment`).
5. **Configurable Inputs**: Bucket name, owner, and deployment environment are parameterized via Terraform input variables.
6. **Outputs**: Exposes the created IAM Role ARN and name for downstream consumption.