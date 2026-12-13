# Secure CloudWatch Log Group for Loan-Processing Audit Events

Below is a Terraform configuration for a CloudWatch log group that aligns with common security-baseline requirements: **encryption at rest with a customer-managed KMS key, defined retention, restricted access via IAM, and tagging for governance/traceability.**

## `main.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "log_retention_days" {
  description = "Number of days to retain audit logs (compliance-driven)"
  type        = number
  default     = 400 # >1 year to satisfy typical financial audit requirements
}

variable "service_name" {
  description = "Name of the microservice emitting logs"
  type        = string
  default     = "loan-processing"
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ---------------------------------------------------------------------------
# KMS Key for Log Encryption
# ---------------------------------------------------------------------------
resource "aws_kms_key" "audit_log_key" {
  description             = "KMS key for encrypting ${var.service_name} audit logs"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnableRootAccountPermissions"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid    = "AllowCloudWatchLogsEncryption"
        Effect = "Allow"
        Principal = {
          Service = "logs.${data.aws_region.current.name}.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
        Condition = {
          ArnLike = {
            "kms:EncryptionContext:aws:logs:arn" = "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/tidewater/${var.service_name}/audit"
          }
        }
      }
    ]
  })

  tags = {
    Environment = var.environment
    Service     = var.service_name
    Purpose     = "audit-log-encryption"
    ManagedBy   = "terraform"
  }
}

resource "aws_kms_alias" "audit_log_key_alias" {
  name          = "alias/${var.service_name}-audit-log-key"
  target_key_id = aws_kms_key.audit_log_key.key_id
}

# ---------------------------------------------------------------------------
# CloudWatch Log Group
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "loan_processing_audit" {
  name              = "/tidewater/${var.service_name}/audit"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.audit_log_key.arn

  # Ensures logs cannot be silently deleted without explicit action
  skip_destroy = true

  tags = {
    Environment = var.environment
    Service     = var.service_name
    DataClass   = "audit"
    Compliance  = "tidewater-security-baseline"
    ManagedBy   = "terraform"
  }
}

# ---------------------------------------------------------------------------
# IAM Policy: Restrict write access to the microservice's execution role only
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "log_write_policy" {
  statement {
    sid    = "AllowLogStreamWrite"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams"
    ]
    resources = [
      "${aws_cloudwatch_log_group.loan_processing_audit.arn}:*"
    ]
  }
}

resource "aws_iam_policy" "loan_processing_log_write" {
  name        = "${var.service_name}-audit-log-write-policy"
  description = "Allows the loan-processing service to write audit logs only"
  policy      = data.aws_iam_policy_document.log_write_policy.json
}

# ---------------------------------------------------------------------------
# IAM Policy: Read-only access for auditors/security team
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "log_read_policy" {
  statement {
    sid    = "AllowAuditLogRead"
    effect = "Allow"
    actions = [
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:DescribeLogGroups",
      "logs:DescribeLogStreams"
    ]
    resources = [
      aws_cloudwatch_log_group.loan_processing_audit.arn,
      "${aws_cloudwatch_log_group.loan_processing_audit.arn}:*"
    ]
  }
}

resource "aws_iam_policy" "loan_processing_log_read" {
  name        = "${var.service_name}-audit-log-read-policy"
  description = "Read-only access to loan-processing audit logs for compliance/security teams"
  policy      = data.aws_iam_policy_document.log_read_policy.json
}

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------
output "log_group_name" {
  value = aws_cloudwatch_log_group.loan_processing_audit.name
}

output "log_group_arn" {
  value = aws_cloudwatch_log_group.loan_processing_audit.arn
}

output "kms_key_arn" {
  value = aws_kms_key.audit_log_key.arn
}

output "log_write_policy_arn" {
  value = aws_iam_policy.loan_processing_log_write.arn
}

output "log_read_policy_arn" {
  value = aws_iam_policy.loan_processing_log_read.arn
}
```

## Security baseline controls addressed

| Control | Implementation |
|---|---|
| **Encryption at rest** | Dedicated customer-managed KMS key with rotation enabled, scoped via encryption context so it can *only* decrypt this log group |
| **Least privilege** | Separate write policy (service role) and read policy (auditors), no wildcard resources |
| **Retention/compliance** | Explicit 400-day retention (adjust to your regulatory requirement — e.g., POPIA / FSCA guidance) |
| **Tamper protection** | `skip_destroy = true` prevents accidental `terraform destroy` from deleting audit trail |
| **Traceability** | Tags for environment, service, data classification, and compliance mapping |
| **Naming convention** | Namespaced path (`/tidewater/loan-processing/audit`) for consistent log organization and ABAC/IAM path-based policies |

## Recommended next steps

1. **Attach the write policy** to the ECS task role / Lambda execution role / EC2 instance profile running the loan-processing service — don't grant broader `logs:*` permissions.
2. **Enable a metric filter + alarm** on this log group for suspicious patterns (e.g., repeated failed loan approvals, privilege escalation attempts) if not already covered elsewhere.
3. **Consider a subscription filter** to stream these audit logs to a centralized SIEM (e.g., Splunk, OpenSearch) or a dedicated S3 bucket with Object Lock for long-term immutable archival, since CloudWatch retention alone may not satisfy multi-year regulatory retention.
4. **Confirm actual retention/legal requirements** with compliance — I used 400 days as a placeholder; South African financial regulations may mandate longer (POPIA/FSCA/FICA-related recordkeeping can extend to 5 years).
5. Run this through `tfsec`/`checkov` in CI as a guardrail against drift from the baseline.

Let me know if you'd like this extended with the SIEM subscription filter, S3 archival with Object Lock, or a CloudWatch metric alarm for anomaly detection.