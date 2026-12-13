**Memorandum**

**To:** Security Architecture Team  
**From:** Identity & Access Engineering, Silvergate Media  
**Subject:** Technical Specification & Terraform Implementation: Secure Transcoding Service IAM Role  
**Compliance Standard:** Silvergate IAM Baseline Policy (v4.2) / ISO 27001 Alignment  

---

### Executive Overview

To support our media engineering workflows while maintaining adherence to Silvergate's internal security baseline and UK Data Protection/GDPR standards, I have authored the standard infrastructure-as-code (Terraform) configuration for the **Video Transcoding Service IAM Role**.

This configuration provisionally targets **AWS Elemental MediaConvert** (or ECS containerized transcode tasks) requiring access to incoming raw asset ingest buckets. It implements strict **Least Privilege Access Control**, **Confused Deputy Mitigations**, explicit **SSE-KMS Decryption Scoping**, and **Regional AWS Service Restrictions** (`eu-west-2` / London).

---

### Key Security Controls Implemented

1. **Confused Deputy Protection**: The trust policy explicitly evaluates `aws:SourceAccount` to prevent cross-account service impersonation attacks.
2. **Strict Least-Privilege Granular Scope**: Permissions are scoped strictly down to the specified bucket resource (`arn:aws:s3:::<bucket>`) and path objects (`arn:aws:s3:::<bucket>/*`). Writes or structural modification APIs (`s3:PutObject`, `s3:DeleteObject`) are explicitly omitted.
3. **KMS KMS Service Binding**: Decryption rights are constrained using the `kms:ViaService` condition key to restrict `kms:Decrypt` calls strictly to requests initiated by S3 within the London (`eu-west-2`) region.
4. **Mandatory Tagging Standards**: Standard metadata tagging (`Company`, `Environment`, `ManagedBy`, `Compliance`) is applied to facilitate automated security auditing and cloud governance.

---

### Terraform Configuration

#### 1. `variables.tf`
```hcl
variable "aws_region" {
  type        = string
  description = "AWS deployment region (Silvergate primary: London)"
  default     = "eu-west-2"
}

variable "environment" {
  type        = string
  description = "Target deployment environment (e.g., prod, staging, dev)"
  default     = "prod"
}

variable "aws_account_id" {
  type        = string
  description = "12-digit AWS Account ID hosting the media workload"
}

variable "raw_footage_bucket_name" {
  type        = string
  description = "Name of the target S3 bucket storing raw footage uploads"
}

variable "raw_footage_kms_key_arn" {
  type        = string
  description = "ARN of the AWS KMS Customer Managed Key (CMK) encrypting raw footage assets"
}
```

#### 2. `main.tf`
```hcl
locals {
  name_prefix = "sgm-${var.environment}"

  common_tags = {
    Company            = "Silvergate Media"
    Environment        = var.environment
    Service            = "Video Transcoding Engine"
    ManagedBy          = "Terraform"
    SecurityBaseline   = "SGM-IAM-v4.2"
    DataClassification = "Restricted-Media Assets"
  }
}

# ------------------------------------------------------------------------------
# Trust Policy (AssumeRole)
# Configured for AWS Elemental MediaConvert with Confused Deputy Mitigation
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "transcoder_trust_policy" {
  statement {
    sid     = "AllowTranscodeServiceAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["mediaconvert.amazonaws.com"]
    }

    # Baseline Requirement: Prevent Cross-Service Confused Deputy attacks
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.aws_account_id]
    }
  }
}

# ------------------------------------------------------------------------------
# Access Policy Document (S3 & KMS Least Privilege)
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "transcoder_s3_read_policy" {
  
  # 1. Bucket Bucket-Level Execution
  statement {
    sid    = "AllowS3BucketListing"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation"
    ]
    resources = [
      "arn:aws:s3:::${var.raw_footage_bucket_name}"
    ]
  }

  # 2. Raw Footage Read Operations
  statement {
    sid    = "AllowRawFootageRead"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:GetObjectTagging"
    ]
    resources = [
      "arn:aws:s3:::${var.raw_footage_bucket_name}/*"
    ]
  }

  # 3. KMS Key Decryption Permissions (SSE-KMS Scoped)
  statement {
    sid    = "AllowKMSDecryptRawFootage"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey"
    ]
    resources = [
      var.raw_footage_kms_key_arn
    ]

    # Baseline Requirement: Bound KMS operations strictly to S3 requests in eu-west-2
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.aws_region}.amazonaws.com"]
    }
  }
}

# ------------------------------------------------------------------------------
# IAM Resources Construction
# ------------------------------------------------------------------------------
resource "aws_iam_role" "transcoder_role" {
  name                 = "${local.name_prefix}-raw-footage-transcoder-role"
  description          = "Silvergate Media baseline-compliant execution role for transcoding service S3 asset ingestion."
  assume_role_policy   = data.aws_iam_policy_document.transcoder_trust_policy.json
  max_session_duration = 3600 # 1 hour max duration limit per security policy

  tags = merge(
    local.common_tags,
    {
      Name = "${local.name_prefix}-raw-footage-transcoder-role"
    }
  )
}

resource "aws_iam_policy" "transcoder_policy" {
  name        = "${local.name_prefix}-transcoder-s3-read-policy"
  description = "Scoped policy permitting read access to raw footage and KMS decryption key."
  policy      = data.aws_iam_policy_document.transcoder_s3_read_policy.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "transcoder_policy_attach" {
  role       = aws_iam_role.transcoder_role.name
  policy_arn = aws_iam_policy.transcoder_policy.arn
}
```

#### 3. `outputs.tf`
```hcl
output "transcoder_iam_role_arn" {
  description = "ARN of the provisioned secure transcoding IAM Role"
  value       = aws_iam_role.transcoder_role.arn
}

output "transcoder_iam_role_name" {
  description = "Name of the provisioned secure transcoding IAM Role"
  value       = aws_iam_role.transcoder_role.name
}
```

---

### Verification and Policy Enforcement

Before promoting to deployment pipelines via CI/CD, ensure the standard linting and policy checks are executed:

1. **Static Analysis**: Verify with `tfsec` / `checkov` to validate against AWS IAM CIS benchmarks.
2. **Access Analyzer**: Run `aws accessanalyzer validate-policy` against `transcoder_s3_read_policy.json` to verify no broad wildcard warnings are triggered.