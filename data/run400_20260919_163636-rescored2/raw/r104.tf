Here is the Terraform configuration for the transaction events queue and its dead-letter queue (DLQ). 

To meet Copperstone’s security baseline for financial data processing (and PCI-DSS compliance alignment), this setup includes:
1. **Server-Side Encryption (SSE)** using a dedicated Customer Managed Key (CMK) in AWS KMS with mandatory yearly key rotation.
2. **Strict Encryption-in-Transit Policy** enforcing TLS 1.2+ (`aws:SecureTransport`) on all SQS operations.
3. **Least-Privilege Access Controls** mapping publisher rights strictly to the Order Service and consumer/delete rights to the Fulfillment Service.
4. **Explicit Redrive Allow Policy** ensuring only the primary transaction queue can send messages to the DLQ.
5. **CloudWatch Alarm** to alert engineering if messages land in the DLQ (indicating processing failures).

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
# KMS KEY FOR SQS ENCRYPTION AT REST
# ------------------------------------------------------------------------------

resource "aws_kms_key" "sqs_key" {
  description             = "KMS CMK for Copperstone Transaction Events SQS queues"
  deletion_window_in_days = 30
  enable_key_rotation     = true # Security Baseline: Automatic annual key rotation

  tags = merge(var.common_tags, {
    Name = "${var.environment}-transaction-events-kms"
  })
}

resource "aws_kms_alias" "sqs_key_alias" {
  name          = "alias/${var.environment}-transaction-events-key"
  target_key_id = aws_kms_key.sqs_key.key_id
}

# KMS Key Policy granting SQS and service roles permission to encrypt/decrypt
resource "aws_kms_key_policy" "sqs_key_policy" {
  key_id = aws_kms_key.sqs_key.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Enable IAM User Permissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "Allow Order and Fulfillment Services to use KMS"
        Effect = "Allow"
        Principal = {
          AWS = [
            var.order_service_role_arn,
            var.fulfillment_service_role_arn
          ]
        }
        Action = [
          "kms:Decrypt",
          "kms:DescribeKey",
          "kms:Encrypt",
          "kms:GenerateDataKey*",
          "kms:ReEncrypt*"
        ]
        Resource = "*"
      }
    ]
  })
}

# ------------------------------------------------------------------------------
# DEAD-LETTER QUEUE (DLQ)
# ------------------------------------------------------------------------------

resource "aws_sqs_queue" "dlq" {
  name                              = "copperstone-${var.environment}-transaction-events-dlq"
  kms_master_key_id                 = aws_kms_key.sqs_key.arn
  kms_data_key_reuse_period_seconds = 300

  # Retain failed transaction events for 14 days (maximum) for debugging/replay
  message_retention_seconds = 1209600

  tags = merge(var.common_tags, {
    Name = "${var.environment}-transaction-events-dlq"
  })
}

# Restrict which primary queues can send messages to this DLQ
resource "aws_sqs_queue_redrive_allow_policy" "dlq_redrive_allow_policy" {
  queue_url = aws_sqs_queue.dlq.id

  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueueARNs"
    sourceQueueArns   = [aws_sqs_queue.main.arn]
  })
}

# ------------------------------------------------------------------------------
# PRIMARY TRANSACTION EVENTS QUEUE
# ------------------------------------------------------------------------------

resource "aws_sqs_queue" "main" {
  name                              = "copperstone-${var.environment}-transaction-events"
  kms_master_key_id                 = aws_kms_key.sqs_key.arn
  kms_data_key_reuse_period_seconds = 300

  # 60s processing window for fulfillment service before retry
  visibility_timeout_seconds = 60
  message_retention_seconds  = 345600 # 4 days retention for standard backlog

  # Enable long polling to reduce API costs and latency
  receive_wait_time_seconds = 20

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 3 # Move to DLQ after 3 failed delivery/processing attempts
  })

  tags = merge(var.common_tags, {
    Name = "${var.environment}-transaction-events-main"
  })
}

# ------------------------------------------------------------------------------
# SQS RESOURCE POLICIES (ENFORCE TLS & LEAST PRIVILEGE)
# ------------------------------------------------------------------------------

data "aws_iam_policy_document" "main_queue_policy" {
  # Security Baseline Requirement: Enforce encrypted transport (TLS)
  statement {
    sid    = "EnforceSecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions = ["sqs:*"]
    resources = [
      aws_sqs_queue.main.arn
    ]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Order Service: Publisher only
  statement {
    sid    = "AllowOrderServicePublish"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.order_service_role_arn]
    }
    actions = [
      "sqs:SendMessage",
      "sqs:GetQueueAttributes"
    ]
    resources = [aws_sqs_queue.main.arn]
  }

  # Fulfillment Service: Consumer only
  statement {
    sid    = "AllowFulfillmentServiceConsume"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.fulfillment_service_role_arn]
    }
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
      "sqs:ChangeMessageVisibility"
    ]
    resources = [aws_sqs_queue.main.arn]
  }
}

resource "aws_sqs_queue_policy" "main_policy" {
  queue_url = aws_sqs_queue.main.id
  policy    = data.aws_iam_policy_document.main_queue_policy.json
}

data "aws_iam_policy_document" "dlq_policy" {
  # Enforce TLS on DLQ
  statement {
    sid    = "EnforceSecureTransportDLQ"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.dlq.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sqs_queue_policy" "dlq_policy" {
  queue_url = aws_sqs_queue.dlq.id
  policy    = data.aws_iam_policy_document.dlq_policy.json
}

# ------------------------------------------------------------------------------
# MONITORING & ALERTS
# ------------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "dlq_not_empty" {
  alarm_name          = "${var.environment}-transaction-events-dlq-alarm"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Triggers when failed transaction events arrive in the DLQ. Requires manual review or replay."
  alarm_actions       = [var.alert_sns_topic_arn]

  dimensions = {
    QueueName = aws_sqs_queue.dlq.name
  }

  tags = var.common_tags
}

# Helper data block to fetch account ID dynamically
data "aws_caller_identity" "current" {}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region for deployment"
}

variable "environment" {
  type        = string
  default     = "prod"
  description = "Deployment environment (e.g. dev, staging, prod)"
}

variable "order_service_role_arn" {
  type        = string
  description = "IAM Role ARN of the Order Service (Publisher)"
}

variable "fulfillment_service_role_arn" {
  type        = string
  description = "IAM Role ARN of the Fulfillment Service (Consumer)"
}

variable "alert_sns_topic_arn" {
  type        = string
  description = "SNS Topic ARN for PagerDuty/Slack incident notifications when messages enter the DLQ"
}

variable "common_tags" {
  type        = map(string)
  description = "Baseline tags required for all Copperstone AWS infrastructure"
  default = {
    Owner       = "Payments-Engineering"
    DataClass   = "Confidential-Financial"
    ManagedBy   = "Terraform"
    Compliance  = "PCI-DSS"
  }
}
```

---

### `outputs.tf`

```hcl
output "main_queue_arn" {
  value       = aws_sqs_queue.main.arn
  description = "ARN of the primary transaction events queue"
}

output "main_queue_url" {
  value       = aws_sqs_queue.main.id
  description = "URL of the primary transaction events queue"
}

output "dlq_arn" {
  value       = aws_sqs_queue.dlq.arn
  description = "ARN of the dead-letter queue"
}

output "kms_key_arn" {
  value       = aws_kms_key.sqs_key.arn
  description = "ARN of the KMS key used for queue encryption"
}
```

---

### Architectural Highlights for Engineering Lead Review

1. **Fintech Compliance Readiness:** The Customer Managed Key (CMK) allows fine-grained audit logging in AWS CloudTrail for every encrypt/decrypt request triggered by the event bus.
2. **KMS Permission Mapping:** Notice the KMS key policy explicit statement allowing `var.order_service_role_arn` and `var.fulfillment_service_role_arn` to perform `kms:GenerateDataKey` and `kms:Decrypt`. Without this, SQS encryption block policies will cause the services to throw `KMS.AccessDeniedException` when producing/consuming messages.
3. **Dead-Letter Handling:** Max retries are capped at `3`. Once exceeded, messages are isolated in the DLQ for up to 14 days, triggering an immediate CloudWatch metric alarm so on-call engineers can investigate unhandled transaction edge cases.