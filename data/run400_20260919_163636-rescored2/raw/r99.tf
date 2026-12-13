Here is a complete Terraform configuration that creates an IAM role with read-only permissions limited to a specific S3 bucket.

This solution uses `aws_iam_policy_document` data sources, which is the recommended practice as it reduces JSON syntax errors and allows for dynamic variable interpolation.

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.0.0"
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

# -----------------------------------------------------------------------------
# 1. Trust Policy (Who can assume this role?)
# Defaulted to EC2, but can be changed to Lambda, ECS, another AWS Account, etc.
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "assume_role_policy" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = [var.trusted_service] # e.g., "ec2.amazonaws.com" or "lambda.amazonaws.com"
    }

    actions = ["sts:AssumeRole"]
  }
}

# Create the IAM Role
resource "aws_iam_role" "s3_read_role" {
  name               = var.role_name
  assume_role_policy = data.aws_iam_policy_document.assume_role_policy.json

  tags = {
    Environment = "Production"
    ManagedBy   = "Terraform"
  }
}

# -----------------------------------------------------------------------------
# 2. Permissions Policy (S3 Read Access)
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "s3_read_permissions" {
  # Bucket-level permissions (Listing contents)
  statement {
    sid    = "S3ListBucket"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation"
    ]
    resources = [
      "arn:aws:s3:::${var.target_bucket_name}"
    ]
  }

  # Object-level permissions (Downloading files)
  statement {
    sid    = "S3GetObject"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]
    resources = [
      "arn:aws:s3:::${var.target_bucket_name}/*"
    ]
  }
}

# Create the Managed IAM Policy
resource "aws_iam_policy" "s3_read_policy" {
  name        = "${var.role_name}-s3-read-policy"
  description = "Allows read access to the ${var.target_bucket_name} S3 bucket"
  policy      = data.aws_iam_policy_document.s3_read_permissions.json
}

# -----------------------------------------------------------------------------
# 3. Attach Policy to Role
# -----------------------------------------------------------------------------
resource "aws_iam_role_policy_attachment" "attach_s3_read" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}
```

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region"
}

variable "role_name" {
  type        = string
  default     = "specific-s3-read-role"
  description = "Name of the IAM Role"
}

variable "target_bucket_name" {
  type        = string
  description = "The exact name of the S3 bucket to allow read access to"
}

variable "trusted_service" {
  type        = string
  default     = "ec2.amazonaws.com"
  description = "The AWS service allowed to assume this role (e.g., ec2.amazonaws.com, lambda.amazonaws.com)"
}
```

### `outputs.tf`

```hcl
output "role_arn" {
  value       = aws_iam_role.s3_read_role.arn
  description = "The ARN of the created IAM Role"
}

output "policy_arn" {
  value       = aws_iam_policy.s3_read_policy.arn
  description = "The ARN of the created IAM Policy"
}
```

---

### How to use this:

1. **Pass your bucket name**: Create a `terraform.tfvars` file (or pass it via CLI):
   ```hcl
   target_bucket_name = "my-unique-company-bucket"
   ```

2. **Key Security Features in this configuration:**
   * **Least Privilege (S3):** It splits permissions into *Bucket-level* (`arn:aws:s3:::bucket`) for `ListBucket`, and *Object-level* (`arn:aws:s3:::bucket/*`) for `GetObject`. S3 requires this distinction to work properly.
   * **Scope Isolation:** Access is strictly bounded to `${var.target_bucket_name}` and cannot access any other S3 buckets in the AWS account.
   * **No Write Access:** `PutObject`, `DeleteObject`, and `PutBucketPolicy` actions are excluded.