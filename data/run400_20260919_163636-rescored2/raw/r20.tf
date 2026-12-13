# Secure IAM Role for S3 Read Access

This configuration implements least-privilege access to a single S3 bucket, with hardened trust conditions and a permission boundary as a defense-in-depth control.

## File structure
```
.
├── variables.tf
├── main.tf
├── policies.tf
└── outputs.tf
```

---

### `variables.tf`

```hcl
variable "bucket_name" {
  description = "Name of the S3 bucket to grant read access to"
  type        = string
}

variable "role_name" {
  description = "Name of the IAM role"
  type        = string
  default     = "s3-read-only-role"
}

variable "trusted_account_id" {
  description = "AWS account ID allowed to assume this role (cross-account trust)"
  type        = string
}

variable "external_id" {
  description = "External ID required for cross-account AssumeRole (mitigates confused deputy)"
  type        = string
  sensitive   = true
}

variable "require_mfa" {
  description = "Require MFA to assume the role"
  type        = bool
  default     = true
}

variable "mfa_max_age_seconds" {
  description = "Maximum age (seconds) of an MFA session allowed to assume the role"
  type        = number
  default     = 3600
}

variable "allowed_source_ips" {
  description = "List of CIDR blocks allowed to assume/use the role. Empty list disables the IP restriction."
  type        = list(string)
  default     = []
}

variable "kms_key_arn" {
  description = "Optional KMS key ARN used to encrypt objects in the bucket (for decrypt permission scoping)"
  type        = string
  default     = null
}

variable "tags" {
  description = "Tags applied to created resources"
  type        = map(string)
  default     = {}
}
```

---

### `policies.tf`

```hcl
data "aws_caller_identity" "current" {}

locals {
  bucket_arn        = "arn:aws:s3:::${var.bucket_name}"
  bucket_object_arn = "arn:aws:s3:::${var.bucket_name}/*"
}

#############################################
# 1. Trust policy — cross-account, external-id
#    and optional MFA/IP enforcement
#############################################
data "aws_iam_policy_document" "trust" {
  statement {
    sid     = "AllowAssumeFromTrustedAccount"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.trusted_account_id}:root"]
    }

    # Mandatory: mitigates the "confused deputy" problem in cross-account trust
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [var.external_id]
    }

    # Enforce MFA presence on the calling principal
    dynamic "condition" {
      for_each = var.require_mfa ? [1] : []
      content {
        test     = "Bool"
        variable = "aws:MultiFactorAuthPresent"
        values   = ["true"]
      }
    }

    # Enforce a maximum MFA session age
    dynamic "condition" {
      for_each = var.require_mfa ? [1] : []
      content {
        test     = "NumericLessThan"
        variable = "aws:MultiFactorAuthAge"
        values   = [tostring(var.mfa_max_age_seconds)]
      }
    }

    # Restrict source IP of the caller, if provided
    dynamic "condition" {
      for_each = length(var.allowed_source_ips) > 0 ? [1] : []
      content {
        test     = "IpAddress"
        variable = "aws:SourceIp"
        values   = var.allowed_source_ips
      }
    }
  }
}

#############################################
# 2. Least-privilege S3 read-only policy
#    Explicit ARNs — no wildcards on resources
#############################################
data "aws_iam_policy_document" "s3_read_only" {
  statement {
    sid    = "ListBucketExplicit"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
    ]
    resources = [local.bucket_arn]

    # Enforce TLS-only requests
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["true"]
    }

    dynamic "condition" {
      for_each = length(var.allowed_source_ips) > 0 ? [1] : []
      content {
        test     = "IpAddress"
        variable = "aws:SourceIp"
        values   = var.allowed_source_ips
      }
    }
  }

  statement {
    sid    = "GetObjectExplicit"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:GetObjectTagging",
    ]
    resources = [local.bucket_object_arn]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["true"]
    }

    dynamic "condition" {
      for_each = length(var.allowed_source_ips) > 0 ? [1] : []
      content {
        test     = "IpAddress"
        variable = "aws:SourceIp"
        values   = var.allowed_source_ips
      }
    }
  }

  # Allow decrypt only if the bucket uses SSE-KMS with a specific key
  dynamic "statement" {
    for_each = var.kms_key_arn != null ? [1] : []
    content {
      sid       = "KMSDecryptForBucketKey"
      effect    = "Allow"
      actions   = ["kms:Decrypt"]
      resources = [var.kms_key_arn]

      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["s3.${data.aws_region.current.name}.amazonaws.com"]
      }
    }
  }

  # Explicit deny as defense-in-depth against non-TLS access to this bucket
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [local.bucket_arn, local.bucket_object_arn]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
  }
}

data "aws_region" "current" {}

#############################################
# 3. Permission boundary — caps maximum
#    privilege even if the role policy is
#    later modified/expanded by mistake
#############################################
data "aws_iam_policy_document" "permission_boundary" {
  statement {
    sid    = "BoundaryAllowOnlyS3ReadAndKMSDecrypt"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:GetObjectTagging",
      "s3:ListBucket",
      "s3:GetBucketLocation",
      "kms:Decrypt",
    ]
    resources = [
      local.bucket_arn,
      local.bucket_object_arn,
      var.kms_key_arn != null ? var.kms_key_arn : "arn:aws:kms:*:${data.aws_caller_identity.current.account_id}:key/nonexistent"
    ]
  }

  statement {
    sid       = "BoundaryDenyAllOtherActions"
    effect    = "Deny"
    not_actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:GetObjectTagging",
      "s3:ListBucket",
      "s3:GetBucketLocation",
      "kms:Decrypt",
    ]
    resources = ["*"]
  }
}
```

---

### `main.tf`

```hcl
resource "aws_iam_policy" "permission_boundary" {
  name        = "${var.role_name}-permission-boundary"
  description = "Maximum permissions boundary for ${var.role_name}"
  policy      = data.aws_iam_policy_document.permission_boundary.json
  tags        = var.tags
}

resource "aws_iam_policy" "s3_read_only" {
  name        = "${var.role_name}-s3-read-policy"
  description = "Least-privilege read-only access to s3://${var.bucket_name}"
  policy      = data.aws_iam_policy_document.s3_read_only.json
  tags        = var.tags
}

resource "aws_iam_role" "s3_read_only" {
  name                 = var.role_name
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = aws_iam_policy.permission_boundary.arn

  # Reasonable session hygiene
  max_session_duration = 3600

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "attach_s3_read" {
  role       = aws_iam_role.s3_read_only.name
  policy_arn = aws_iam_policy.s3_read_only.arn
}
```

---

### `outputs.tf`

```hcl
output "role_arn" {
  description = "ARN of the IAM role granting read-only S3 access"
  value       = aws_iam_role.s3_read_only.arn
}

output "role_name" {
  value = aws_iam_role.s3_read_only.name
}

output "permission_boundary_arn" {
  value = aws_iam_policy.permission_boundary.arn
}
```

---

## Example `terraform.tfvars`

```hcl
bucket_name         = "my-company-secure-data"
trusted_account_id  = "111122223333"
external_id         = "CHANGE-ME-use-a-random-uuid-per-consumer"
require_mfa         = true
mfa_max_age_seconds = 3600
allowed_source_ips  = ["203.0.113.0/24"]
tags = {
  Environment = "prod"
  ManagedBy   = "terraform"
}
```

⚠️ Store `external_id` in a secrets manager (e.g., AWS Secrets Manager, TF Cloud sensitive variable) — never commit it in plaintext.

---

## Best practices applied

| Control | Implementation |
|---|---|
| **Least privilege / no wildcard resources** | Policy explicitly lists `arn:aws:s3:::bucket` (for `ListBucket`) and `arn:aws:s3:::bucket/*` (for object actions) — no `*` on resources. |
| **Permission boundary** | `aws_iam_policy.permission_boundary` caps the role's effective permissions regardless of future policy changes, using an explicit allow + `Deny` on `NotAction`. |
| **Cross-account trust hardening** | Trust policy requires `sts:ExternalId` to prevent confused-deputy attacks. |
| **MFA enforcement** | `aws:MultiFactorAuthPresent` and `aws:MultiFactorAuthAge` conditions on `AssumeRole`. |
| **Network restriction** | Optional `aws:SourceIp` condition on both assume-role and resource policies. |
| **Encryption in transit** | `aws:SecureTransport` condition denies non-TLS S3 access. |
| **KMS scoping** | If SSE-KMS is used, `kms:Decrypt` is scoped to a specific key ARN and constrained via `kms:ViaService`. |
| **Session hygiene** | `max_session_duration` limited to 1 hour. |
| **Auditability** | Resources tagged; policies are separate, named, and documented for easier review/CloudTrail correlation. |

### Notes / recommended follow-ups
- Enable **AWS CloudTrail + S3 access logging** on the target bucket to audit actual usage of this role.
- Enable **S3 Block Public Access** and **default encryption** on the bucket itself (not shown here, as it's bucket-side config — happy to add an `aws_s3_bucket` hardening block if useful).
- Rotate the `external_id` periodically and treat it as a secret, not just an identifier.
- Consider AWS Organizations SCPs as an additional guardrail layer complementing the permission boundary.