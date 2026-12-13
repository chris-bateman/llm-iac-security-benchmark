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
  region = "us-east-1"
}

# --- Inputs ---
variable "bucket_name" {
  description = "Name of the S3 bucket to allow read access to"
  type        = string
}

variable "role_name" {
  description = "Name of the IAM role to create"
  type        = string
  default     = "s3-read-role"
}

# Principal that can assume this role (example: EC2)
data "aws_iam_policy_document" "assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

# IAM role
resource "aws_iam_role" "s3_read_role" {
  name               = var.role_name
  assume_role_policy = data.aws_iam_policy_document.assume_role.json
}

# Read-only policy for one specific bucket
data "aws_iam_policy_document" "s3_read_policy" {
  statement {
    sid    = "ListBucket"
    effect = "Allow"
    actions = [
      "s3:ListBucket"
    ]
    resources = [
      "arn:aws:s3:::${var.bucket_name}"
    ]
  }

  statement {
    sid    = "GetObjects"
    effect = "Allow"
    actions = [
      "s3:GetObject"
    ]
    resources = [
      "arn:aws:s3:::${var.bucket_name}/*"
    ]
  }
}

# Attach policy inline to role
resource "aws_iam_role_policy" "s3_read_inline" {
  name   = "${var.role_name}-s3-read"
  role   = aws_iam_role.s3_read_role.id
  policy = data.aws_iam_policy_document.s3_read_policy.json
}
```

Example `terraform.tfvars`:

```hcl
bucket_name = "my-specific-bucket"
role_name   = "app-read-bucket-role"
```

If you want a different trusted principal (e.g., Lambda, another AWS account, OIDC), I can adjust the `assume_role` policy accordingly.