```hcl
###############################################################################
# Tidewater Lending - Secure CloudWatch Log Group for Loan Processing Audit Logs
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

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  log_group_name = "/tidewater/${var.environment}/loan-processing/audit"
  common_tags = {
    Application   = "loan-processing"
    Environment   = var.environment
    DataClass     = "Confidential"
    LogType       = "Audit"
    Owner         = "Platform"
    ManagedBy     = "Terraform"
    Compliance    = "InternalSecurityBaseline"
  }
}

###############################################################################
# KMS CMK for CloudWatch Logs encryption-at-rest
###############################################################################

data "aws_iam_policy_document" "logs_kms_key_policy" {
  statement {
    sid    = "EnableRootPermissions"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow CloudWatch Logs service to use the key only for this log group
  statement {
    sid    = "AllowCloudWatchLogsUseOfKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey"
    ]
    resources = ["*"]

    condition {
      test     = "ArnEquals"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:${local.log_group_name}"]
    }
  }
}

resource "aws_kms_key" "audit_logs" {
  description             = "CMK for Tidewater loan-processing audit CloudWatch log group"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.logs_kms_key_policy.json

  tags = local.common_tags
}

resource "aws_kms_alias" "audit_logs" {
  name          = "alias/tidewater-${var.environment}-loan-audit-logs"
  target_key_id = aws_kms_key.audit_logs.key_id
}

###############################################################################
# Secure CloudWatch Log Group
###############################################################################

resource "aws_cloudwatch_log_group" "loan_processing_audit" {
  name              = local.log_group_name
  retention_in_days = var.audit_log_retention_days
  kms_key_id        = aws_kms_key.audit_logs.arn

  # Guardrail: avoid accidental deletion of audit trail
  lifecycle {
    prevent_destroy = true
  }

  tags = local.common_tags
}

###############################################################################
# Least-privilege policy for the loan-processing microservice to write logs
###############################################################################

data "aws_iam_policy_document" "loan_service_log_write" {
  statement {
    sid    = "AllowWriteAuditLogs"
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

resource "aws_iam_policy" "loan_service_log_write" {
  name        = "tidewater-${var.environment}-loan-audit-log-write"
  description = "Allow loan-processing service to write audit events to dedicated log group"
  policy      = data.aws_iam_policy_document.loan_service_log_write.json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "attach_log_write_policy" {
  role       = var.loan_processing_role_name
  policy_arn = aws_iam_policy.loan_service_log_write.arn
}
```

```hcl
###############################################################################
# variables.tf
###############################################################################

variable "aws_region" {
  description = "AWS region for Tidewater workload"
  type        = string
  default     = "af-south-1"
}

variable "environment" {
  description = "Deployment environment (e.g., prod, staging)"
  type        = string
}

variable "loan_processing_role_name" {
  description = "IAM role name used by the loan-processing microservice"
  type        = string
}

variable "audit_log_retention_days" {
  description = "Retention period for audit logs"
  type        = number
  default     = 3653 # 10 years

  validation {
    condition = contains([
      1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1827, 3653
    ], var.audit_log_retention_days)
    error_message = "CloudWatch retention must be one of AWS supported values."
  }
}
```

If you want, I can also provide this as a reusable Terraform module (`modules/secure_audit_log_group`) with inputs/outputs for all Tidewater services.