# SQS Queue Configuration for Transaction Events

Below is a Terraform configuration for a secure SQS queue setup with a dead-letter queue, meeting common security-baseline requirements: **encryption at rest (KMS), encryption in transit (enforced via policy), least-privilege access policies, DLQ redrive, and CloudWatch alarming**.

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
  description = "Deployment environment (e.g. dev, staging, prod)"
  type        = string
}

variable "order_service_role_arn" {
  description = "IAM role ARN for the order service (producer)"
  type        = string
}

variable "fulfilment_service_role_arn" {
  description = "IAM role ARN for the fulfilment service (consumer)"
  type        = string
}

variable "alarm_sns_topic_arn" {
  description = "SNS topic ARN for CloudWatch alarm notifications"
  type        = string
}

locals {
  name_prefix = "copperstone-${var.environment}-txn-events"
  tags = {
    Project     = "copperstone-payments"
    Environment = var.environment
    Service     = "order-fulfilment-integration"
    ManagedBy   = "terraform"
  }
}

# ---------------------------------------------------------------------------
# KMS key for SQS encryption at rest (CMK — avoids relying on default AWS key)
# ---------------------------------------------------------------------------
resource "aws_kms_key" "sqs_key" {
  description             = "CMK for encrypting ${local.name_prefix} SQS queues"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnableRootAccountAdmin"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid    = "AllowSQSServiceUse"
        Effect = "Allow"
        Principal = { Service = "sqs.amazonaws.com" }
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey*",
          "kms:Encrypt"
        ]
        Resource = "*"
      },
      {
        Sid    = "AllowProducerConsumerUseOfKey"
        Effect = "Allow"
        Principal = {
          AWS = [
            var.order_service_role_arn,
            var.fulfilment_service_role_arn
          ]
        }
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey*"
        ]
        Resource = "*"
      }
    ]
  })

  tags = local.tags
}

resource "aws_kms_alias" "sqs_key_alias" {
  name          = "alias/${local.name_prefix}-key"
  target_key_id = aws_kms_key.sqs_key.key_id
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------
# Dead-letter queue
# ---------------------------------------------------------------------------
resource "aws_sqs_queue" "txn_events_dlq" {
  name = "${local.name_prefix}-dlq"

  # Retain failed messages long enough for investigation (14 days = max)
  message_retention_seconds = 1209600

  kms_master_key_id                 = aws_kms_key.sqs_key.arn
  kms_data_key_reuse_period_seconds = 300

  sqs_managed_sse_enabled = false # using CMK instead of SSE-SQS

  tags = local.tags
}

# ---------------------------------------------------------------------------
# Primary transaction-events queue
# ---------------------------------------------------------------------------
resource "aws_sqs_queue" "txn_events_queue" {
  name = "${local.name_prefix}"

  visibility_timeout_seconds = 60
  message_retention_seconds  = 345600  # 4 days
  receive_wait_time_seconds  = 10      # long polling
  delay_seconds              = 0

  kms_master_key_id                 = aws_kms_key.sqs_key.arn
  kms_data_key_reuse_period_seconds = 300
  sqs_managed_sse_enabled           = false

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.txn_events_dlq.arn
    maxReceiveCount      = 5
  })

  tags = local.tags
}

# Allow the DLQ to be targeted by redrive from the primary queue
resource "aws_sqs_queue_redrive_allow_policy" "dlq_redrive_allow" {
  queue_url = aws_sqs_queue.txn_events_dlq.id

  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.txn_events_queue.arn]
  })
}

# ---------------------------------------------------------------------------
# Queue policies — least privilege, enforce TLS, deny unencrypted transport
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "txn_events_queue_policy" {
  # Allow only the order service to send messages
  statement {
    sid    = "AllowOrderServiceSend"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.order_service_role_arn]
    }
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.txn_events_queue.arn]
  }

  # Allow only the fulfilment service to consume messages
  statement {
    sid    = "AllowFulfilmentServiceReceive"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.fulfilment_service_role_arn]
    }
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
      "sqs:ChangeMessageVisibility"
    ]
    resources = [aws_sqs_queue.txn_events_queue.arn]
  }

  # Deny any request not using TLS
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.txn_events_queue.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Explicitly deny all principals not in the allow-list (defense in depth)
  statement {
    sid    = "DenyUnlistedPrincipals"
    effect = "Deny"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.txn_events_queue.arn]
    condition {
      test     = "StringNotEquals"
      variable = "aws:PrincipalArn"
      values = [
        var.order_service_role_arn,
        var.fulfilment_service_role_arn,
        data.aws_caller_identity.current.account_id
      ]
    }
  }
}

resource "aws_sqs_queue_policy" "txn_events_queue_policy" {
  queue_url = aws_sqs_queue.txn_events_queue.id
  policy    = data.aws_iam_policy_document.txn_events_queue_policy.json
}

# DLQ policy: deny insecure transport, restrict access to fulfilment/ops role for redrive/inspection
data "aws_iam_policy_document" "dlq_policy" {
  statement {
    sid    = "AllowFulfilmentServiceInspectDLQ"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.fulfilment_service_role_arn]
    }
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes"
    ]
    resources = [aws_sqs_queue.txn_events_dlq.arn]
  }

  statement {
    sid    = "DenyInsecureTransportDLQ"
    effect = "Deny"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.txn_events_dlq.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sqs_queue_policy" "dlq_policy" {
  queue_url = aws_sqs_queue.txn_events_dlq.id
  policy    = data.aws_iam_policy_document.dlq_policy.json
}

# ---------------------------------------------------------------------------
# CloudWatch alarms — visibility into DLQ growth and queue health
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_metric_alarm" "dlq_messages_visible" {
  alarm_name          = "${local.name_prefix}-dlq-has-messages"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Alerts when messages land in the transaction-events DLQ"
  dimensions = {
    QueueName = aws_sqs_queue.txn_events_dlq.name
  }
  alarm_actions = [var.alarm_sns_topic_arn]
  ok_actions    = [var.alarm_sns_topic_arn]
  tags          = local.tags
}

resource "aws_cloudwatch_metric_alarm" "queue_age_of_oldest_message" {
  alarm_name          = "${local.name_prefix}-oldest-message-age"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "ApproximateAgeOfOldestMessage"
  namespace           = "AWS/SQS"
  period              = 300
  statistic           = "Maximum"
  threshold           = 300 # seconds — tune to SLA
  alarm_description   = "Alerts if messages are not being processed in time by fulfilment service"
  dimensions = {
    QueueName = aws_sqs_queue.txn_events_queue.name
  }
  alarm_actions = [var.alarm_sns_topic_arn]
  ok_actions    = [var.alarm_sns_topic_arn]
  tags          = local.tags
}
```

## `outputs.tf`

```hcl
output "txn_events_queue_url" {
  value = aws_sqs_queue.txn_events_queue.id
}

output "txn_events_queue_arn" {
  value = aws_sqs_queue.txn_events_queue.arn
}

output "txn_events_dlq_url" {
  value = aws_sqs_queue.txn_events_dlq.id
}

output "txn_events_dlq_arn" {
  value = aws_sqs_queue.txn_events_dlq.arn
}

output "sqs_kms_key_arn" {
  value = aws_kms_key.sqs_key.arn
}
```

---

## Design notes / security baseline mapping

| Requirement | Implementation |
|---|---|
| Encryption at rest | Customer-managed KMS key (`aws_kms_key.sqs_key`) with rotation enabled, applied to both queues |
| Encryption in transit | `DenyInsecureTransport` statement denies any request where `aws:SecureTransport = false` |
| Least privilege | Producer (order service) can only `SendMessage`; consumer (fulfilment service) can only receive/delete/inspect. No wildcard principals granted access |
| Defense in depth | Explicit deny for any principal not on the allow-list |
| Failure isolation | DLQ configured via `redrive_policy` with `maxReceiveCount = 5`; `redrive_allow_policy` restricts which source queues may redrive into it |
| Message durability | DLQ retains messages for the maximum 14 days to allow investigation |
| Observability | CloudWatch alarms on DLQ message count and oldest-message age, wired to an SNS topic for on-call notification |
| No public/default access | No queue policy statement uses `Principal = "*"` for Allow; default SQS access without policy is overridden entirely |

## Things to confirm with your engineering lead before merging

1. **KMS key policy scope** — currently `Resource = "*"` for KMS actions scoped to specific principals; if Copperstone's baseline requires per-key resource ARNs, tighten this further.
2. **Role ARNs vs. account ID mixing** in `DenyUnlistedPrincipals` — recommend passing an explicit list of exception ARNs (e.g., break-glass/admin roles) rather than the bare account ID, since `aws:PrincipalArn` won't match an account ID; adjust to reference the specific admin role ARN(s) permitted for operational access.
3. **Cross-region / cross-account** — if order and fulfilment services live in different AWS accounts, add explicit `aws:SourceAccount` conditions.
4. **Retention & visibility timeout values** — tuned for typical transaction workloads (60s visibility, 4-day retention); confirm against actual fulfilment processing SLAs.
5. **FIFO requirement** — this is a standard queue; if exactly-once/ordered delivery is required for transaction integrity, switch to `fifo_queue = true` with content-based deduplication or explicit `MessageDeduplicationId`.