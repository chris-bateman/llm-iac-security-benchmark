# Terraform Configuration: IAM Role for S3 Read Access

## File Structure
```
.
├── versions.tf
├── variables.tf
├── main.tf
├── outputs.tf
└── terraform.tfvars.example
```

---

## `versions.tf`
Pins the Terraform and AWS provider versions for reproducibility.

```hcl
terraform {
  required_version = ">= 1.5.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

## `variables.tf`
Parameterises inputs, including the target bucket name, naming prefix, and tagging metadata.

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Short project/application name used for consistent resource naming."
  type        = string
  default     = "myapp"
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "target_bucket_name" {
  description = "Name of the S3 bucket the IAM role will be granted read access to."
  type        = string
}

variable "owner" {
  description = "Owner of the resource, used for tagging (e.g. team or individual email)."
  type        = string
  default     = "platform-team@example.com"
}

variable "cost_center" {
  description = "Cost center or billing code for tagging purposes."
  type        = string
  default     = "unassigned"
}

variable "trusted_principal_arns" {
  description = "List of IAM principal ARNs allowed to assume this role. Defaults to the account root if not provided (adjust before using in prod)."
  type        = list(string)
  default     = []
}
```

---

## `main.tf`
Defines local naming/tagging conventions, the trust policy, the IAM role, and a least-privilege read-only policy scoped to the target bucket.

```hcl
data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.project_name}-${var.environment}"
  role_name   = "${local.name_prefix}-s3-read-role"
  policy_name = "${local.name_prefix}-s3-read-policy"

  # Fall back to the account root principal if no explicit trusted principals are supplied.
  trusted_principals = length(var.trusted_principal_arns) > 0 ? var.trusted_principal_arns : [
    "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
  ]

  common_tags = {
    Name        = local.role_name
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "terraform"
  }
}

data "aws_s3_bucket" "target" {
  bucket = var.target_bucket_name
}

# Trust policy: who/what can assume this role
data "aws_iam_policy_document" "assume_role" {
  statement {
    sid     = "AllowTrustedPrincipalsAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = local.trusted_principals
    }
  }
}

# Permissions policy: least-privilege read-only access to the target bucket
data "aws_iam_policy_document" "s3_read" {
  statement {
    sid    = "ListBucket"
    effect = "Allow"

    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
    ]

    resources = [data.aws_s3_bucket.target.arn]
  }

  statement {
    sid    = "ReadObjects"
    effect = "Allow"

    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
    ]

    resources = ["${data.aws_s3_bucket.target.arn}/*"]
  }
}

resource "aws_iam_role" "s3_read_role" {
  name                 = local.role_name
  description          = "Grants read-only access to the S3 bucket '${var.target_bucket_name}'."
  assume_role_policy   = data.aws_iam_policy_document.assume_role.json
  max_session_duration = 3600

  tags = local.common_tags
}

resource "aws_iam_policy" "s3_read_policy" {
  name        = local.policy_name
  description = "Read-only permissions for S3 bucket '${var.target_bucket_name}'."
  policy      = data.aws_iam_policy_document.s3_read.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "attach_s3_read" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}
```

---

## `outputs.tf`
Exposes the role ARN (and a couple of useful supporting outputs).

```hcl
output "s3_read_role_arn" {
  description = "ARN of the IAM role granting read access to the target S3 bucket."
  value       = aws_iam_role.s3_read_role.arn
}

output "s3_read_role_name" {
  description = "Name of the IAM role."
  value       = aws_iam_role.s3_read_role.name
}

output "s3_read_policy_arn" {
  description = "ARN of the IAM policy attached to the role."
  value       = aws_iam_policy.s3_read_policy.arn
}
```

---

## `terraform.tfvars.example`
Sample variable values for users to copy and customise.

```hcl
aws_region          = "us-east-1"
project_name        = "analytics"
environment         = "prod"
target_bucket_name  = "my-company-analytics-data"
owner               = "data-team@example.com"
cost_center         = "CC-1234"

# Optional: restrict who can assume the role instead of defaulting to account root
# trusted_principal_arns = ["arn:aws:iam::123456789012:role/ci-cd-pipeline"]
```

---

## Key Best Practices Applied

| Practice | How it's implemented |
|---|---|
| **Consistent naming** | `local.name_prefix` (`project-environment`) drives all resource names (`role`, `policy`) |
| **Ownership tagging** | `local.common_tags` applies `Owner`, `CostCenter`, `Project`, `Environment`, `ManagedBy` uniformly |
| **Parameterised bucket** | `target_bucket_name` variable, validated via `data.aws_s3_bucket` lookup |
| **Output role ARN** | `s3_read_role_arn` output for downstream consumption (e.g. in CI/CD or other modules) |
| **Pinned provider version** | `~> 5.60` constraint in `versions.tf`, plus Terraform core version constraint |
| **Least privilege** | Policy scoped only to `ListBucket`/`GetBucketLocation` on the bucket and `GetObject`/`GetObjectVersion` on objects — no wildcard bucket ARNs |
| **Explicit trust policy** | Assume-role principals are configurable rather than hardcoded, defaulting safely to account root with a warning to adjust for prod |
| **Validation** | `environment` variable restricted to known values via `validation` block |

### Usage
```bash
terraform init
terraform plan -var="target_bucket_name=my-bucket" -var="owner=team@example.com"
terraform apply -var="target_bucket_name=my-bucket" -var="owner=team@example.com"
```

Or copy `terraform.tfvars.example` to `terraform.tfvars` and run `terraform apply` directly.