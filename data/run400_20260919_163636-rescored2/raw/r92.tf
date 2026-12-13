Here is the production-ready Terraform configuration for the critical billing alerts SNS topic. 

This configuration follows AWS security best practices and meets high-compliance SaaS security baselines (e.g., SOC 2 Type II / ISO 27001 readiness) by implementing **Server-Side Encryption with Customer Managed Keys (CMK)**, **enforced TLS in transit**, **CloudWatch delivery status logging**, **automatic key rotation**, and **least-privilege topic access policies**.

---

### `main.tf`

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

# ------------------------------------------------------------------------------
# Data Sources & Local Variables
# ------------------------------------------------------------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name_prefix = "redwood-billing-alerts"
  tags = {
    Company     = "Redwood Notifications"
    Environment = var.environment
    ManagedBy   = "Terraform"
    Service     = "Billing"
    DataClass   = "Confidential"
  }
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., prod, staging)"
  default     = "prod"
}

# ------------------------------------------------------------------------------
# 1. Dedicated KMS Key for Server-Side Encryption (SSE)
# ------------------------------------------------------------------------------
resource "aws_kms_key" "sns_encryption_key" {
  description             = "KMS CMK for encrypting Redwood billing alerts SNS topic"
  deletion_window_in_days = 30
  enable_key_rotation     = true # Baseline Requirement: Enable annual key rotation

  policy = data.aws_iam_policy_document.kms_key_policy.json

  tags = merge(local.tags, {
    Name = "${local.name_prefix}-kms-${var.environment}"
  })
}

resource "aws_kms_alias" "sns_encryption_key_alias" {
  name          = "alias/${local.name_prefix}-${var.environment}"
  target_key_id = aws_kms_key.sns_encryption_key.key_id
}

# KMS Key Policy strictly scoping access to SNS and the AWS Account Root
data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid    = "Enable IAM User Permissions"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "Allow SNS to use the key"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*"
    ]
    resources = ["*"]
  }

  statement {
    sid    = "Allow CloudWatch Alarm Publishing"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*"
    ]
    resources = ["*"]
  }
}

# ------------------------------------------------------------------------------
# 2. CloudWatch IAM Role for Delivery Logging Feedback
# ------------------------------------------------------------------------------
resource "aws_iam_role" "sns_feedback_role" {
  name = "${local.name_prefix}-sns-feedback-role-${var.environment}"

  assume_role_policy = data.aws_iam_policy_document.sns_feedback_assume_role.json
  tags               = local.tags
}

data "aws_iam_policy_document" "sns_feedback_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy_attachment" "sns_feedback_logs" {
  role       = aws_iam_role.sns_feedback_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonSNSRole"
}

# ------------------------------------------------------------------------------
# 3. Secure SNS Topic
# ------------------------------------------------------------------------------
resource "aws_sns_topic" "billing_alerts" {
  name              = "${local.name_prefix}-critical-${var.environment}"
  kms_master_key_id = aws_kms_key.sns_encryption_key.id

  # Enable CloudWatch Logging for Auditability & Debugging (HTTP/SQS endpoints)
  sqs_success_feedback_role_arn    = aws_iam_role.sns_feedback_role.arn
  sqs_failure_feedback_role_arn    = aws_iam_role.sns_feedback_role.arn
  sqs_success_feedback_sample_rate = 100

  http_success_feedback_role_arn    = aws_iam_role.sns_feedback_role.arn
  http_failure_feedback_role_arn    = aws_iam_role.sns_feedback_role.arn
  http_success_feedback_sample_rate = 100

  tags = merge(local.tags, {
    Name = "${local.name_prefix}-critical-${var.environment}"
  })
}

# ------------------------------------------------------------------------------
# 4. Strict SNS Topic Policy (Enforce SSL & Restrict Principals)
# ------------------------------------------------------------------------------
resource "aws_sns_topic_policy" "billing_alerts_policy" {
  arn    = aws_sns_topic.billing_alerts.arn
  policy = data.aws_iam_policy_document.sns_topic_policy.json
}

data "aws_iam_policy_document" "sns_topic_policy" {
  # Security Rule 1: Explicitly Deny non-SSL/TLS requests in-transit
  statement {
    sid    = "EnforceSecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions = [
      "sns:Publish",
      "sns:Subscribe"
    ]
    resources = [aws_sns_topic.billing_alerts.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Security Rule 2: Limit Publish permissions to the account owner / specific services
  statement {
    sid    = "AllowPublishingFromAccount"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions = [
      "sns:Publish"
    ]
    resources = [aws_sns_topic.billing_alerts.arn]
  }

  # Security Rule 3: Allow AWS CloudWatch Alarms to publish billing events to this topic
  statement {
    sid    = "AllowCloudWatchAlarmsToPublish"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["cloudwatch.amazonaws.com"]
    }
    actions = [
      "sns:Publish"
    ]
    resources = [aws_sns_topic.billing_alerts.arn]
  }
}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------
output "sns_topic_arn" {
  description = "ARN of the critical billing alerts SNS topic"
  value       = aws_sns_topic.billing_alerts.arn
}

output "kms_key_arn" {
  description = "ARN of the KMS encryption key securing the SNS topic"
  value       = aws_kms_key.sns_encryption_key.arn
}
```

---

### Security Baseline Highlights Implemented:

1. **At-Rest Encryption (SSE-KMS):** Utilizes a dedicated AWS KMS **Customer Managed Key (CMK)** instead of default AWS managed keys. Automatic annual key rotation (`enable_key_rotation = true`) is explicitly configured.
2. **In-Transit Encryption Policy:** The topic policy explicitly includes an `EnforceSecureTransport` statement with `effect = "Deny"`. Any publish or subscribe attempts made via plain HTTP (unencrypted) are rejected automatically.
3. **Least Privilege Resource Access:** Restricts `sns:Publish` access exclusively to CloudWatch Alarms and trusted IAM identities within Redwood's AWS account. Prevented public or unauthorized cross-account publishing.
4. **Auditability & Logging:** CloudWatch delivery status logging is enabled for both SQS and HTTPS protocol subscribers (`100%` sampling rate) to ensure all failed delivery events leave an actionable audit trail for the Ops team.
5. **Tag Baseline:** Enforces tagging for compliance, environment context, and data sensitivity (`DataClass = "Confidential"`).