**Terraform Configuration: IAM Role for S3 Read Access**
===========================================================

### Overview

This Terraform configuration creates an IAM role that grants read access to a specific S3 bucket. It follows general infrastructure best practices, including consistent resource naming, descriptive tags, and parameterization.

### Configuration

```terraform
# File: main.tf

# Pin the AWS provider version
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 4.0.0"
    }
  }
}

# Configure the AWS provider
provider "aws" {
  region = "us-west-2"
}

# Input variable for the target S3 bucket name
variable "target_bucket_name" {
  type        = string
  description = "The name of the S3 bucket to grant read access to"
}

# Create an IAM role for S3 read access
resource "aws_iam_role" "s3_read_role" {
  name        = "s3-read-role"
  description = "IAM role granting read access to S3 bucket ${var.target_bucket_name}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "sts.amazonaws.com"
        }
        Effect = "Allow"
      }
    ]
  })

  tags = {
    Owner       = "Your Name"
    Environment = "dev"
    Purpose     = "Grant read access to S3 bucket"
  }
}

# Create an IAM policy for S3 read access
resource "aws_iam_policy" "s3_read_policy" {
  name        = "s3-read-policy"
  description = "Policy granting read access to S3 bucket ${var.target_bucket_name}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "s3:GetObject",
          "s3:ListBucket",
        ]
        Resource = [
          "arn:aws:s3:::${var.target_bucket_name}",
          "arn:aws:s3:::${var.target_bucket_name}/*",
        ]
        Effect = "Allow"
      }
    ]
  })

  tags = {
    Owner       = "Your Name"
    Environment = "dev"
    Purpose     = "Grant read access to S3 bucket"
  }
}

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "s3_read_attachment" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}

# Output the ARN of the IAM role
output "s3_read_role_arn" {
  value       = aws_iam_role.s3_read_role.arn
  description = "The ARN of the IAM role granting read access to S3 bucket ${var.target_bucket_name}"
}
```

### Example Usage

To use this configuration, create a `terraform.tfvars` file with the following content:
```terraform
target_bucket_name = "my-bucket-name"
```
Then, run the following commands:
```bash
terraform init
terraform apply
```
This will create the IAM role and policy, and output the ARN of the IAM role. You can then use this ARN to grant read access to the specified S3 bucket.