Here is a production-ready, secure Terraform configuration that creates an IAM role with restricted read-only access to a specific S3 bucket while enforcing security best practices.

### Security Highlights Implemented
1. **Least Privilege (Explicit ARNs)**: Separates bucket-level (`s3:ListBucket`) and object-level (`s3:GetObject`) actions using exact resource ARNs with no wildcards in the resource fields.
2. **Confused Deputy Prevention (`sts:ExternalId`)**: Enforces an External ID condition on cross-account role assumption.
3. **Multi-Factor Authentication (MFA)**: Enforces active MFA for role assumption.
4. **IP Address Whitelisting**: Restricts access to specific CIDR blocks via `aws:SourceIp`.
5. **Permissions Boundary**: Attaches an IAM permissions boundary to set the maximum allowable permissions ceiling for the role.

---

### Terraform Configuration (`main.tf`)

```hcl
terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 4.0.0"
    }
  }
}

# ------------------------------------------------------------------------------
# Input Variables
# ------------------------------------------------------------------------------

variable "target_s3_bucket_arn" {
  type        = string
  description = "The exact ARN of the target S3 bucket (e.g., arn:aws:s3:::my-secure-bucket)"
  
  validation {
    condition     = can(regex("^arn:aws:s3:::[a-z0-9.-]+$", var.target_s3_bucket_arn))
    error_message = "The target_s3_bucket_arn must be a valid S3 bucket ARN."
  }
}

variable "trusted_account_id" {
  type        = string
  description = "The 12-digit AWS Account ID allowed to assume this role"

  validation {
    condition     = can(regex("^[0-9]{12}$", var.trusted_account_id))
    error_message = "The trusted_account_id must be a 12-digit AWS account number."
  }
}

variable "external_id" {
  type        = string
  description = "External ID for cross-account access (prevents the confused deputy problem)"
  sensitive   = true
}

variable "allowed_source_ips" {
  type        = list(string)
  description = "List of allowed CIDR blocks permitted to invoke actions through this role"
  default     = ["203.0.113.0/24"] # Replace with your trusted corporate IP range
}

# ------------------------------------------------------------------------------
# 1. Permissions Boundary Policy
# ------------------------------------------------------------------------------

data "aws_iam_policy_document" "permissions_boundary_doc" {
  statement {
    sid       = "RestrictToS3ReadOperationsOnly"
    effect    = "Allow"
    actions   = [
      "s3:Get*",
      "s3:List*"
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "permissions_boundary" {
  name        = "s3-read-role-permissions-boundary"
  description = "Defines the maximum permissions ceiling for the S3 read role."
  policy      = data.aws_iam_policy_document.permissions_boundary_doc.json
}

# ------------------------------------------------------------------------------
# 2. Trust Policy (AssumeRole with MFA & External ID)
# ------------------------------------------------------------------------------

data "aws_iam_policy_document" "trust_policy" {
  statement {
    sid     = "CrossAccountAssumeRoleWithMFAAndExternalId"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.trusted_account_id}:root"]
    }

    # Requires External ID to prevent confused deputy attack
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [var.external_id]
    }

    # Enforces active MFA when assuming the role
    condition {
      test     = "Bool"
      variable = "aws:MultiFactorAuthPresent"
      values   = ["true"]
    }
  }
}

# ------------------------------------------------------------------------------
# 3. S3 Read Access Policy (Scoped to Specific Resource ARNs)
# ------------------------------------------------------------------------------

data "aws_iam_policy_document" "s3_read_access_doc" {
  # Bucket-level permissions
  statement {
    sid    = "AllowS3BucketListAndMetadata"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation"
    ]
    resources = [
      var.target_s3_bucket_arn
    ]

    condition {
      test     = "IpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_source_ips
    }
  }

  # Object-level permissions
  statement {
    sid    = "AllowS3ObjectRead"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]
    resources = [
      "${var.target_s3_bucket_arn}/*"
    ]

    condition {
      test     = "IpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_source_ips
    }
  }
}

resource "aws_iam_policy" "s3_read_policy" {
  name        = "s3-bucket-read-only-policy"
  description = "Grants strict read-only access to a specific S3 bucket and object path."
  policy      = data.aws_iam_policy_document.s3_read_access_doc.json
}

# ------------------------------------------------------------------------------
# 4. IAM Role Resource Definition
# ------------------------------------------------------------------------------

resource "aws_iam_role" "s3_read_role" {
  name                 = "s3-cross-account-reader-role"
  description          = "IAM Role granting restricted read-only access to a single S3 bucket."
  assume_role_policy   = data.aws_iam_policy_document.trust_policy.json
  permissions_boundary = aws_iam_policy.permissions_boundary.arn

  tags = {
    SecurityClass = "Restricted"
    Environment   = "Production"
  }
}

resource "aws_iam_role_policy_attachment" "attach_s3_read" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------

output "role_arn" {
  description = "ARN of the created IAM Role"
  value       = aws_iam_role.s3_read_role.arn
}
```

---

### Example usage via `terraform.tfvars`

```hcl
target_s3_bucket_arn = "arn:aws:s3:::my-company-sensitive-data"
trusted_account_id   = "123456789012"
external_id          = "Unique-Secret-Key-987123"
allowed_source_ips   = ["198.51.100.0/24"]
```