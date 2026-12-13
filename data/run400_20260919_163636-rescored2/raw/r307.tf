Great request — here’s a clean Terraform configuration following those best practices.

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # pin to major version 5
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
  description = "AWS region where IAM resources are managed."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project or application name used for resource naming."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)."
  type        = string
}

variable "owner" {
  description = "Owner of this infrastructure (team or individual)."
  type        = string
}

variable "bucket_name" {
  description = "Name of the target S3 bucket this role can read from."
  type        = string
}

variable "assume_role_principal" {
  description = "AWS principal allowed to assume this role (e.g., ec2.amazonaws.com)."
  type        = string
  default     = "ec2.amazonaws.com"
}
```

### `main.tf`
```hcl
locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = {
    Name        = "${local.name_prefix}-s3-read-role"
    Project     = var.project
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }
}

data "aws_iam_policy_document" "assume_role" {
  statement {
    sid     = "AllowAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = [var.assume_role_principal]
    }
  }
}

resource "aws_iam_role" "s3_read_role" {
  name               = "${local.name_prefix}-s3-read-role"
  description        = "IAM role granting read-only access to S3 bucket ${var.bucket_name}"
  assume_role_policy = data.aws_iam_policy_document.assume_role.json
  tags               = local.common_tags
}

data "aws_iam_policy_document" "s3_read_access" {
  statement {
    sid    = "AllowListBucket"
    effect = "Allow"
    actions = [
      "s3:ListBucket"
    ]
    resources = [
      "arn:aws:s3:::${var.bucket_name}"
    ]
  }

  statement {
    sid    = "AllowGetObjects"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]
    resources = [
      "arn:aws:s3:::${var.bucket_name}/*"
    ]
  }
}

resource "aws_iam_role_policy" "s3_read_inline" {
  name   = "${local.name_prefix}-s3-read-policy"
  role   = aws_iam_role.s3_read_role.id
  policy = data.aws_iam_policy_document.s3_read_access.json
}
```

### `outputs.tf`
```hcl
output "s3_read_role_arn" {
  description = "ARN of the IAM role with read-only access to the specified S3 bucket."
  value       = aws_iam_role.s3_read_role.arn
}
```

---

If you want, I can also provide:
- a version using a **managed IAM policy** instead of inline policy, or
- a version where the role can be assumed by an **AWS account/role ARN** (not just a service principal).