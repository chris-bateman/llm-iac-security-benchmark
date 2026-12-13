# Terraform Configuration: IAM Role for S3 Read Access

This configuration creates an IAM role with a policy granting read-only access to a specific S3 bucket.

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
└── versions.tf
```

## `versions.tf`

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
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "bucket_name" {
  description = "Name of the S3 bucket to grant read access to"
  type        = string
}

variable "role_name" {
  description = "Name of the IAM role"
  type        = string
  default     = "s3-read-only-role"
}

variable "trusted_principal_type" {
  description = "Type of principal allowed to assume the role (e.g., Service, AWS)"
  type        = string
  default     = "Service"
}

variable "trusted_principal_identifiers" {
  description = "List of identifiers for the trusted principal (e.g., ec2.amazonaws.com)"
  type        = list(string)
  default     = ["ec2.amazonaws.com"]
}

variable "tags" {
  description = "Tags to apply to resources"
  type        = map(string)
  default     = {}
}
```

## `main.tf`

```hcl
# --------------------------------------------------
# Reference existing S3 bucket (must already exist)
# --------------------------------------------------
data "aws_s3_bucket" "target" {
  bucket = var.bucket_name
}

# --------------------------------------------------
# Trust policy: who/what can assume this role
# --------------------------------------------------
data "aws_iam_policy_document" "assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = var.trusted_principal_type
      identifiers = var.trusted_principal_identifiers
    }
  }
}

# --------------------------------------------------
# IAM Role
# --------------------------------------------------
resource "aws_iam_role" "s3_read_role" {
  name               = var.role_name
  assume_role_policy = data.aws_iam_policy_document.assume_role.json
  tags               = var.tags
}

# --------------------------------------------------
# Permission policy: read-only access to the bucket
# --------------------------------------------------
data "aws_iam_policy_document" "s3_read_only" {
  # Permissions to list objects within the bucket
  statement {
    sid    = "ListBucket"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation"
    ]
    resources = [
      data.aws_s3_bucket.target.arn
    ]
  }

  # Permissions to read objects within the bucket
  statement {
    sid    = "GetObjects"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]
    resources = [
      "${data.aws_s3_bucket.target.arn}/*"
    ]
  }
}

resource "aws_iam_policy" "s3_read_only" {
  name        = "${var.role_name}-policy"
  description = "Read-only access to S3 bucket: ${var.bucket_name}"
  policy      = data.aws_iam_policy_document.s3_read_only.json
  tags        = var.tags
}

# --------------------------------------------------
# Attach policy to role
# --------------------------------------------------
resource "aws_iam_role_policy_attachment" "attach_s3_read" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_only.arn
}
```

## `outputs.tf`

```hcl
output "role_arn" {
  description = "ARN of the created IAM role"
  value       = aws_iam_role.s3_read_role.arn
}

output "role_name" {
  description = "Name of the created IAM role"
  value       = aws_iam_role.s3_read_role.name
}

output "policy_arn" {
  description = "ARN of the created IAM policy"
  value       = aws_iam_policy.s3_read_only.arn
}
```

## Usage Example

Create a `terraform.tfvars` file:

```hcl
aws_region  = "us-east-1"
bucket_name = "my-existing-bucket-name"
role_name   = "my-app-s3-read-role"

trusted_principal_type        = "Service"
trusted_principal_identifiers = ["ec2.amazonaws.com"]

tags = {
  Environment = "production"
  ManagedBy   = "terraform"
}
```

Then run:

```bash
terraform init
terraform plan
terraform apply
```

## Notes & Customization Options

- **Trust Policy**: The default trust relationship allows EC2 instances to assume this role. Change `trusted_principal_type` and `trusted_principal_identifiers` to match your use case:
  - For **Lambda**: `["lambda.amazonaws.com"]`
  - For **another AWS account**: `trusted_principal_type = "AWS"`, `trusted_principal_identifiers = ["arn:aws:iam::123456789012:root"]`
  - For **a specific IAM user**: `identifiers = ["arn:aws:iam::123456789012:user/username"]`

- **Bucket Creation**: This configuration assumes the S3 bucket **already exists** (via `data` source). If you want Terraform to create the bucket too, replace the `data "aws_s3_bucket"` block with a `resource "aws_s3_bucket"` block instead.

- **Least Privilege**: The policy grants only `GetObject`, `GetObjectVersion`, `ListBucket`, and `GetBucketLocation` — no write/delete permissions.

- **Scoped Access**: To restrict to a specific prefix/folder within the bucket, modify the resource ARN, e.g.:
  ```hcl
  resources = ["${data.aws_s3_bucket.target.arn}/reports/*"]
  ```