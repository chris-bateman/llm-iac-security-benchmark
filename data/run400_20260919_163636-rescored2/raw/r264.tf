```hcl
############################################
# Terraform >= 1.5, AWS Provider >= 5.x
############################################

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
  name_prefix    = "copperstone-${var.environment}-transactions"
  queue_name     = "${local.name_prefix}-events"
  dlq_name       = "${local.name_prefix}-events-dlq"
  common_tags = {
    Service     = "payments"
    Owner       = "backend"
    Environment = var.environment
    ManagedBy   = "terraform"
    DataClass   = "sensitive"
  }
}

############################################
# KMS key for SQS encryption (CMK)
############################################

data "aws_iam_policy_document" "sqs_kms_key_policy" {
  statement {
    sid = "EnableRootPermissions"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow SQS service to use this key in this account/region
  statement {
    sid = "AllowSQSServiceUseOfKey"
    principals {
      type        = "Service"
      identifiers = ["sqs.amazonaws.com"]
    }
    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:DescribeKey"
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
      values   = ["sqs.${data.aws_region.current.name}.amazonaws.com"]
    }
  }
}

resource "aws_kms_key" "sqs" {
  description             = "CMK for Copperstone transaction SQS queues"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.sqs_kms_key_policy.json

  tags = local.common_tags
}

resource "aws_kms_alias" "sqs" {
  name          = "alias/${local.name_prefix}-sqs"
  target_key_id = aws_kms_key.sqs.key_id
}

############################################
# Dead-letter queue
############################################

resource "aws_sqs_queue" "txn_events_dlq" {
  name                              = local.dlq_name
  kms_master_key_id                 = aws_kms_key.sqs.arn
  kms_data_key_reuse_period_seconds = 300
  message_retention_seconds         = 1209600 # 14 days

  tags = local.common_tags
}

############################################
# Primary queue
############################################

resource "aws_sqs_queue" "txn_events" {
  name                              = local.queue_name
  kms_master_key_id                 = aws_kms_key.sqs.arn
  kms_data_key_reuse_period_seconds = 300
  message_retention_seconds         = 345600  # 4 days
  visibility_timeout_seconds        = 60
  receive_wait_time_seconds         = 20      # long polling

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.txn_events_dlq.arn
    maxReceiveCount     = var.max_receive_count
  })

  tags = local.common_tags
}

# Restrict which source queue can redrive to this DLQ
resource "aws_sqs_queue_redrive_allow_policy" "txn_dlq_allow" {
  queue_url = aws_sqs_queue.txn_events_dlq.id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.txn_events.arn]
  })
}

############################################
# Queue policies
# - Deny non-TLS requests
# - Allow only explicit producer/consumer roles
############################################

data "aws_iam_policy_document" "txn_events_queue_policy" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.txn_events.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  dynamic "statement" {
    for_each = length(var.producer_role_arns) > 0 ? [1] : []
    content {
      sid    = "AllowProducersSendMessage"
      effect = "Allow"
      principals {
        type        = "AWS"
        identifiers = var.producer_role_arns
      }
      actions = [
        "sqs:SendMessage",
        "sqs:GetQueueAttributes",
        "sqs:GetQueueUrl"
      ]
      resources = [aws_sqs_queue.txn_events.arn]
    }
  }

  dynamic "statement" {
    for_each = length(var.consumer_role_arns) > 0 ? [1] : []
    content {
      sid    = "AllowConsumersProcessMessage"
      effect = "Allow"
      principals {
        type        = "AWS"
        identifiers = var.consumer_role_arns
      }
      actions = [
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage",
        "sqs:ChangeMessageVisibility",
        "sqs:GetQueueAttributes",
        "sqs:GetQueueUrl"
      ]
      resources = [aws_sqs_queue.txn_events.arn]
    }
  }
}

resource "aws_sqs_queue_policy" "txn_events" {
  queue_url = aws_sqs_queue.txn_events.id
  policy    = data.aws_iam_policy_document.txn_events_queue_policy.json
}

data "aws_iam_policy_document" "txn_events_dlq_policy" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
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

  dynamic "statement" {
    for_each = length(var.dlq_consumer_role_arns) > 0 ? [1] : []
    content {
      sid    = "AllowDLQConsumers"
      effect = "Allow"
      principals {
        type        = "AWS"
        identifiers = var.dlq_consumer_role_arns
      }
      actions = [
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage",
        "sqs:ChangeMessageVisibility",
        "sqs:GetQueueAttributes",
        "sqs:GetQueueUrl"
      ]
      resources = [aws_sqs_queue.txn_events_dlq.arn]
    }
  }
}

resource "aws_sqs_queue_policy" "txn_events_dlq" {
  queue_url = aws_sqs_queue.txn_events_dlq.id
  policy    = data.aws_iam_policy_document.txn_events_dlq_policy.json
}

############################################
# Variables
############################################

variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "environment" {
  type        = string
  description = "Environment name (e.g. dev, staging, prod)"
}

variable "max_receive_count" {
  type        = number
  description = "How many receives before message moves to DLQ"
  default     = 5
}

variable "producer_role_arns" {
  type        = list(string)
  description = "IAM role ARNs allowed to publish transaction events"
  default     = []
}

variable "consumer_role_arns" {
  type        = list(string)
  description = "IAM role ARNs allowed to consume transaction events"
  default     = []
}

variable "dlq_consumer_role_arns" {
  type        = list(string)
  description = "IAM role ARNs allowed to consume/replay DLQ messages"
  default     = []
}
```

Use `producer_role_arns` for the order service role, `consumer_role_arns` for the fulfilment service role, and `dlq_consumer_role_arns` for your ops/replay worker role. This gives you encryption at rest (CMK), TLS-only access, least-privilege queue access, and a restricted DLQ redrive path.