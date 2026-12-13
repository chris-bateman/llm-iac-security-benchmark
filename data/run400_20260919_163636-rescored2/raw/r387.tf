Here's a Terraform configuration that follows best practices for creating an IAM role with read-only access to a specific S3 bucket:

```hcl
# Pin AWS provider version for stability
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pin to latest 5.x series; adjust as needed
    }
  }
}

# Provider configuration (adjust region as needed)
provider "aws" {
  region = var.aws_region
}

# Input variable for the target S3 bucket name
variable "s3_bucket_name" {
  description = "Name of the S3 bucket to grant read access to"
  type        = string
}

# Input variable for AWS region (optional, defaults to us-east-1)
variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "us-east-1"
}

# Input variable for role name suffix (optional, for uniqueness)
variable "role_name_suffix" {
  description = "Suffix for the IAM role name (e.g., 'read-access')"
  type        = string
  default     = "read-access"
}

# Generate a unique role name using the bucket name and suffix
locals {
  role_name = "s3-${var.s3_bucket_name}-${var.role_name_suffix}"
}

# IAM Role for S3 read access
resource "aws_iam_role" "s3_read_role" {
  name = local.role_name

  # Trust policy allowing assumed by services (e.g., EC2, Lambda, etc.)
  # Adjust as needed for your use case (e.g., add more services)
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })

  # Tags for ownership and management
  tags = {
    Name        = local.role_name
    Purpose     = "S3-read-access"
    Bucket      = var.s3_bucket_name
    ManagedBy   = "Terraform"
    Owner       = var.owner_email
    Environment = var.environment
  }
}

# IAM Policy for S3 read-only access to the specific bucket
resource "aws_iam_policy" "s3_read_policy" {
  name        = "${local.role_name}-policy"
  description = "Read-only access to S3 bucket: ${var.s3_bucket_name}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ListBucket"
        Effect = "Allow"
        Action = [
          "s3:ListBucket"
        ]
        Resource = "arn:aws:s3:::${var.s3_bucket_name}"
      },
      {
        Sid    = "GetBucketLocation"
        Effect = "Allow"
        Action = [
          "s3:GetBucketLocation"
        ]
        Resource = "arn:aws:s3:::${var.s3_bucket_name}"
      },
      {
        Sid    = "GetObject"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:GetObjectVersion"
        ]
        Resource = "arn:aws:s3:::${var.s3_bucket_name}/*"
      }
    ]
  })

  tags = {
    Name        = "${local.role_name}-policy"
    Purpose     = "S3-read-access"
    Bucket      = var.s3_bucket_name
    ManagedBy   = "Terraform"
    Owner       = var.owner_email
    Environment = var.environment
  }
}

# Attach the policy to the role
resource "aws_iam_role_policy_attachment" "s3_read_attachment" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}

# Optional: Input variables for tagging (required for tags above)
variable "owner_email" {
  description = "Email of the team/person responsible for this resource"
  type        = string
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
}

# Output the role ARN
output "s3_read_role_arn" {
  description = "ARN of the IAM role with S3 read access"
  value       = aws_iam_role.s3_read_role.arn
}
```

### Key Best Practices Implemented:

1. **Version Pinning**: AWS provider pinned to `~> 5.0` for stability and predictable upgrades.
2. **Parameterization**: Bucket name is an input variable; region and role suffix are configurable.
3. **Consistent Naming**: Role and policy names derived from bucket name + suffix for clarity and uniqueness.
4. **Descriptive Tags**: Tags include `Name`, `Purpose`, `Bucket`, `ManagedBy`, `Owner`, and `Environment` for governance and cost allocation.
5. **Least Privilege**: Policy grants only `s3:ListBucket`, `s3:GetBucketLocation`, `s3:GetObject`, and `s3:GetObjectVersion` on the specific bucket and its objects.
6. **Separation of Concerns**: Policy is a separate resource, allowing independent management and reuse.
7. **Explicit Resource References**: Uses `local.role_name` to avoid duplication and ensure consistency.
8. **Scalable Trust Policy**: Includes EC2 as a principal (common use case); easily extendable for Lambda, etc.

### Usage Example:

```hcl
module "s3-read-role" {
  source          = "./path/to/module"
  s3_bucket_name  = "my-secure-bucket"
  owner_email     = "devops@example.com"
  environment     = "prod"
}
```

> **Note**: Adjust the `assume_role_policy` Principal to match your use case (e.g., `lambda.amazonaws.com`, `iam.amazonaws.com`, or external AWS accounts). For cross-account access, use `AWS` principal with account ID.

Let me know if you'd like to add support for external principals, MFA, or session duration!