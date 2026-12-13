```hcl
############################################
# versions.tf
############################################
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

############################################
# provider.tf
############################################
provider "aws" {
  region = var.aws_region
}

############################################
# variables.tf
############################################
variable "aws_region" {
  description = "AWS region for Redwood Notifications infra."
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix for all resources."
  type        = string
  default     = "redwood"
}

variable "environment" {
  description = "Environment name (e.g., prod, staging)."
  type        = string
  default     = "prod"
}

variable "billing_alert_publisher_role_arns" {
  description = "IAM role ARNs allowed to publish critical billing alerts."
  type        = list(string)

  validation {
    condition     = length(var.billing_alert_publisher_role_arns) > 0
    error_message = "At least one publisher IAM role ARN must be provided."
  }
}

variable "ops_https_endpoints" {
  description = "Operations staff HTTPS endpoints for alert fanout (e.g. PagerDuty/EventBridge intake)."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for ep in var.ops_https_endpoints : startswith(lower(ep), "https://")
    ])
    error_message = "All ops endpoints must use HTTPS."
  }
}

variable "tags" {
  description = "Additional tags."
  type        = map(string)
  default     = {}
}

############################################
# data.tf
############################################
data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

############################################
# kms.tf
############################################
data "aws_iam_policy_document" "sns_kms_key_policy" {
  statement {
    sid    = "EnableRootAccountAdmin"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow SNS service in this account/region to use the key for encryption operations.
  statement {
    sid    = "AllowSNSServiceUseOfKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }

    actions = [
      "kms:GenerateDataKey",
      "kms:Decrypt"
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["sns.${data.aws_region.current.name}.amazonaws.com"]
    }
  }
}

resource "aws_kms_key" "sns_billing_alerts" {
  description             = "KMS CMK for Redwood critical billing SNS topic encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.sns_kms_key_policy.json

  tags = merge(var.tags, {
    Name        = "${var.name_prefix}-${var.environment}-sns-billing-alerts-kms"
    Environment = var.environment
    ManagedBy   = "Terraform"
    DataClass   = "Confidential"
  })
}

resource "aws_kms_alias" "sns_billing_alerts" {
  name          = "alias/${var.name_prefix}-${var.environment}-sns-billing-alerts"
  target_key_id = aws_kms_key.sns_billing_alerts.key_id
}

############################################
# sns.tf
############################################
resource "aws_sns_topic" "critical_billing_alerts" {
  name              = "${var.name_prefix}-${var.environment}-critical-billing-alerts"
  kms_master_key_id = aws_kms_key.sns_billing_alerts.arn

  tags = merge(var.tags, {
    Name        = "${var.name_prefix}-${var.environment}-critical-billing-alerts"
    Environment = var.environment
    ManagedBy   = "Terraform"
    Severity    = "critical"
  })
}

data "aws_iam_policy_document" "critical_billing_alerts_topic_policy" {
  # Topic owner full control
  statement {
    sid    = "AllowAccountOwnerFullAccess"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    actions = [
      "SNS:GetTopicAttributes",
      "SNS:SetTopicAttributes",
      "SNS:AddPermission",
      "SNS:RemovePermission",
      "SNS:DeleteTopic",
      "SNS:Subscribe",
      "SNS:ListSubscriptionsByTopic",
      "SNS:Publish",
      "SNS:Receive"
    ]

    resources = [aws_sns_topic.critical_billing_alerts.arn]

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceOwner"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  # Enforce TLS for SNS API calls
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    actions   = ["SNS:*"]
    resources = [aws_sns_topic.critical_billing_alerts.arn]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Only approved billing roles can publish
  statement {
    sid    = "AllowApprovedPublishers"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = var.billing_alert_publisher_role_arns
    }

    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.critical_billing_alerts.arn]
  }
}

resource "aws_sns_topic_policy" "critical_billing_alerts" {
  arn    = aws_sns_topic.critical_billing_alerts.arn
  policy = data.aws_iam_policy_document.critical_billing_alerts_topic_policy.json
}

# Fan out to operations tooling/staff endpoints (HTTPS only)
resource "aws_sns_topic_subscription" "ops_https" {
  for_each = toset(var.ops_https_endpoints)

  topic_arn = aws_sns_topic.critical_billing_alerts.arn
  protocol  = "https"
  endpoint  = each.value
}

############################################
# outputs.tf
############################################
output "critical_billing_alerts_topic_arn" {
  description = "ARN of the secure SNS topic for critical billing alerts."
  value       = aws_sns_topic.critical_billing_alerts.arn
}

output "critical_billing_alerts_kms_key_arn" {
  description = "KMS key ARN used to encrypt SNS messages."
  value       = aws_kms_key.sns_billing_alerts.arn
}
```

Example `terraform.tfvars`:

```hcl
environment = "prod"

billing_alert_publisher_role_arns = [
  "arn:aws:iam::123456789012:role/redwood-billing-alert-producer"
]

ops_https_endpoints = [
  "https://events.pagerduty.com/integration/xxxx/enqueue",
  "https://ops-webhook.redwood-notifications.com/sns/billing-critical"
]

tags = {
  Team        = "platform"
  Service     = "notifications"
  Compliance  = "internal-security-baseline"
  CostCenter  = "engineering"
}
```

