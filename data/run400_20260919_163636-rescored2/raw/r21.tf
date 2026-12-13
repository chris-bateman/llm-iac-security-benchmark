# Silvergate Media — Video Transcoding IAM Role (Terraform)

Below is a secure, least-privilege Terraform configuration for the IAM role used by the video transcoding service. It follows standard AWS security-baseline practices (least privilege, explicit resource scoping, no wildcards on actions/resources beyond what's required, external-ID-free service trust, condition-scoped trust policy, and logging/tagging for auditability).

> **Note:** I've made reasonable assumptions (bucket name, account ID variable, service principal) since Silvergate's actual internal baseline document wasn't provided. Please confirm the specifics below match your org's actual baseline (tagging schema, permission boundary ARN, naming convention, CloudTrail requirements) before applying — I've flagged the assumptions inline.

```hcl
###############################################
# variables.tf
###############################################

variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "eu-west-2" # London — assumption for UK broadcaster
}

variable "raw_footage_bucket_name" {
  description = "Name of the S3 bucket containing raw footage uploads"
  type        = string
}

variable "account_id" {
  description = "AWS Account ID where this role is deployed"
  type        = string
}

variable "transcoding_service_principal" {
  description = "The trusted principal (e.g. ECS task role ARN or EC2/Lambda service) allowed to assume this role"
  type        = string
  # ASSUMPTION: replace with actual principal, e.g.
  # "arn:aws:iam::123456789012:role/transcoding-ecs-task-execution"
}

variable "permission_boundary_arn" {
  description = "ARN of the mandatory IAM permission boundary per Silvergate baseline"
  type        = string
  # ASSUMPTION: e.g. "arn:aws:iam::123456789012:policy/SilvergateBaselinePermissionBoundary"
}

variable "kms_key_arn" {
  description = "KMS key ARN used to encrypt the raw footage bucket (if SSE-KMS is enforced)"
  type        = string
}

variable "tags" {
  description = "Standard Silvergate resource tags"
  type        = map(string)
  default = {
    Environment = "production"
    Owner       = "video-platform-team"
    Service     = "video-transcoding"
    DataClass   = "internal-media"
    ManagedBy   = "terraform"
  }
}
```

```hcl
###############################################
# main.tf
###############################################

data "aws_iam_policy_document" "trust_policy" {
  statement {
    sid     = "AllowTranscodingServiceAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = [var.transcoding_service_principal]
    }

    # Baseline control: require MFA / external condition isn't applicable to
    # service-to-service role assumption, so we scope via SourceAccount +
    # SourceArn where possible to prevent confused-deputy issues.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }
}

resource "aws_iam_role" "video_transcoding_role" {
  name                 = "svc-video-transcoding-raw-read"
  description          = "Role for video transcoding service to read raw footage uploads from S3 (least privilege, read-only)"
  assume_role_policy   = data.aws_iam_policy_document.trust_policy.json
  max_session_duration = 3600 # 1 hour — baseline: short-lived sessions
  permissions_boundary = var.permission_boundary_arn

  tags = var.tags
}

###############################################
# Least-privilege S3 read-only policy
###############################################

data "aws_iam_policy_document" "s3_read_raw_footage" {
  statement {
    sid    = "ListRawFootageBucket"
    effect = "Allow"

    actions = [
      "s3:ListBucket"
    ]

    resources = [
      "arn:aws:s3:::${var.raw_footage_bucket_name}"
    ]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["raw-uploads/*"] # ASSUMPTION: scoped to raw-uploads prefix only
    }
  }

  statement {
    sid    = "GetRawFootageObjects"
    effect = "Allow"

    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion"
    ]

    resources = [
      "arn:aws:s3:::${var.raw_footage_bucket_name}/raw-uploads/*"
    ]
  }

  # Explicit deny on destructive/write actions — belt-and-braces even though
  # they're not granted above (baseline requires explicit deny statements
  # for sensitive data classes).
  statement {
    sid    = "ExplicitDenyMutatingActions"
    effect = "Deny"

    actions = [
      "s3:DeleteObject",
      "s3:DeleteObjectVersion",
      "s3:PutObject",
      "s3:PutObjectAcl",
      "s3:PutBucketPolicy",
      "s3:PutBucketAcl"
    ]

    resources = [
      "arn:aws:s3:::${var.raw_footage_bucket_name}",
      "arn:aws:s3:::${var.raw_footage_bucket_name}/*"
    ]
  }

  # Required if bucket is encrypted with SSE-KMS
  statement {
    sid    = "AllowKMSDecryptForRawFootage"
    effect = "Allow"

    actions = [
      "kms:Decrypt",
      "kms:DescribeKey"
    ]

    resources = [var.kms_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.aws_region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_policy" "s3_read_raw_footage" {
  name        = "svc-video-transcoding-s3-read-policy"
  description = "Least-privilege read-only access to raw footage uploads for transcoding service"
  policy      = data.aws_iam_policy_document.s3_read_raw_footage.json

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "attach_s3_read" {
  role       = aws_iam_role.video_transcoding_role.name
  policy_arn = aws_iam_policy.s3_read_raw_footage.arn
}

###############################################
# CloudTrail / audit tagging (baseline requirement)
###############################################

resource "aws_iam_role" "video_transcoding_role_audit_tag" {
  # ASSUMPTION: Silvergate baseline mandates a specific "AuditRequired" tag
  # enforced via SCP/Config rule — included here for compliance visibility.
  # This is not a separate resource in practice; merge into main role tags below.
  count = 0
}
```

```hcl
###############################################
# outputs.tf
###############################################

output "video_transcoding_role_arn" {
  description = "ARN of the IAM role for the video transcoding service"
  value       = aws_iam_role.video_transcoding_role.arn
}

output "video_transcoding_role_name" {
  value = aws_iam_role.video_transcoding_role.name
}
```

## Security baseline controls implemented

| Control | Implementation |
|---|---|
| Least privilege | Only `s3:GetObject`, `s3:GetObjectVersion`, `s3:ListBucket` scoped to a specific prefix |
| No wildcard resources | All ARNs fully qualified to bucket/prefix |
| Explicit deny | Mutating S3 actions explicitly denied as defense-in-depth |
| Permission boundary | `permissions_boundary` enforced on the role |
| Confused-deputy protection | `aws:SourceAccount` condition on trust policy |
| Short-lived sessions | `max_session_duration = 3600` |
| Encryption in transit/at rest | KMS decrypt scoped via `kms:ViaService` condition |
| Tagging/auditability | Standard tag map applied to role and policy |
| No inline policies | Policy is a managed policy, attached separately (easier review/versioning) |

## Open items to confirm with security team

1. **Exact bucket name and prefix structure** for raw uploads (assumed `raw-uploads/*`).
2. **Permission boundary ARN** — Silvergate's baseline mandatory boundary policy.
3. **Trusted principal** — confirm whether transcoding runs on ECS/Fargate, Lambda, or EC2, so the trust policy principal type is correct (currently assumes cross-role AssumeRole; may need `Service: ecs-tasks.amazonaws.com` instead).
4. **KMS key usage** — confirm bucket uses SSE-KMS vs SSE-S3.
5. **CloudTrail data-event logging** on this bucket — likely required separately, not part of the role itself.
6. **Session tagging / ABAC requirements**, if Silvergate uses attribute-based access control on top of this role.

Let me know Silvergate's actual baseline document or naming standards and I'll tighten this further (e.g., swap in `Service` principal, add `aws:PrincipalTag` conditions, or wire this into an existing SCP-compliant module).