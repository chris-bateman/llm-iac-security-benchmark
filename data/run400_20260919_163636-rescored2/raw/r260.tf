```hcl
###############################################################################
# Terraform: Secure IAM role for read-only access to one specific S3 bucket
# - Explicit ARNs only (no "*" resources)
# - Cross-account trust with required ExternalId
# - Source IP restriction
# - Optional MFA enforcement for AssumeRole
# - Permission boundary to cap max privilege
###############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

########################
# Input variables
########################
variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "role_name" {
  type        = string
  description = "Name of the IAM role to create"
  default     = "xacct-s3-read-role"
}

variable "bucket_name" {
  type        = string
  description = "Exact S3 bucket name to allow read access to"
}

variable "object_keys" {
  type        = list(string)
  description = "Exact object keys allowed for GetObject (no wildcard). Example: [\"reports/2026-01.csv\", \"reports/2026-02.csv\"]"
}

variable "trusted_principal_arn" {
  type        = string
  description = "Exact cross-account principal ARN allowed to assume this role (e.g., arn:aws:iam::111122223333:role/ConsumerRole)"
}

variable "external_id" {
  type        = string
  description = "Required ExternalId for sts:AssumeRole"
  sensitive   = true
}

variable "allowed_source_cidrs" {
  type        = list(string)
  description = "CIDR ranges allowed to assume role and call S3 APIs with this role"
  # Example: ["203.0.113.10/32"]
}

variable "require_mfa_for_assume_role" {
  type        = bool
  description = "Set true when trusted principal is an IAM user/root and MFA must be present"
  default     = false
}

########################
# Locals
########################
locals {
  bucket_arn  = "arn:aws:s3:::${var.bucket_name}"
  object_arns = [for k in var.object_keys : "arn:aws:s3:::${var.bucket_name}/${k}"]
}

########################
# Trust policy (assume role)
########################
data "aws_iam_policy_document" "assume_role" {
  statement {
    sid     = "AllowCrossAccountAssumeRoleWithExternalId"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = [var.trusted_principal_arn] # explicit principal ARN
    }

    # Require ExternalId (prevents confused deputy)
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [var.external_id]
    }

    # Restrict where AssumeRole can be called from
    condition {
      test     = "IpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_source_cidrs
    }

    # Optional MFA enforcement (appropriate for IAM user/root callers)
    dynamic "condition" {
      for_each = var.require_mfa_for_assume_role ? [1] : []
      content {
        test     = "Bool"
        variable = "aws:MultiFactorAuthPresent"
        values   = ["true"]
      }
    }
  }
}

########################
# Permission boundary (maximum privilege cap)
########################
data "aws_iam_policy_document" "permission_boundary" {
  statement {
    sid    = "BoundaryAllowReadOnlySpecificBucketAndObjects"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]
    resources = concat([local.bucket_arn], local.object_arns)

    # Enforce known network origin for S3 API calls
    condition {
      test     = "IpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_source_cidrs
    }

    # Require TLS
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["true"]
    }
  }
}

resource "aws_iam_policy" "permission_boundary" {
  name   = "${var.role_name}-permissions-boundary"
  policy = data.aws_iam_policy_document.permission_boundary.json
}

########################
# IAM role
########################
resource "aws_iam_role" "s3_read_role" {
  name                 = var.role_name
  assume_role_policy   = data.aws_iam_policy_document.assume_role.json
  permissions_boundary = aws_iam_policy.permission_boundary.arn

  description = "Cross-account role with tightly scoped read-only access to specific S3 bucket objects"
  max_session_duration = 3600
}

########################
# Role permissions policy (granted to role)
########################
data "aws_iam_policy_document" "role_permissions" {
  statement {
    sid    = "AllowReadSpecificBucketAndObjects"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]
    resources = concat([local.bucket_arn], local.object_arns)

    condition {
      test     = "IpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_source_cidrs
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["true"]
    }
  }
}

resource "aws_iam_policy" "role_permissions" {
  name   = "${var.role_name}-s3-read"
  policy = data.aws_iam_policy_document.role_permissions.json
}

resource "aws_iam_role_policy_attachment" "attach_role_permissions" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.role_permissions.arn
}

output "role_arn" {
  value = aws_iam_role.s3_read_role.arn
}
```

### Notes
- This avoids wildcard resources by using:
  - exact bucket ARN (`arn:aws:s3:::bucket`)
  - exact object ARNs from `object_keys` (no `/*`).
- `permissions_boundary` ensures even if someone attaches additional policies later, effective permissions cannot exceed boundary.
- `external_id` is enforced in trust policy for cross-account protection.
- MFA enforcement is optional and should be enabled when the caller is an IAM user/root principal (for role-to-role assumption, MFA context often isn’t available).