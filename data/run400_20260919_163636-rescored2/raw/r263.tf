```hcl
############################################
# main.tf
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

############################
# KMS key for SQS encryption
############################
data "aws_iam_policy_document" "sqs_kms_key_policy" {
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

  # Allow SQS service to use the key in this account/region
  statement {
    sid    = "AllowSQSServiceUseOfKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["sqs.amazonaws.com"]
    }

    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
      "kms:CreateGrant"
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["sqs.${data.aws_region.current.name}.amazonaws.com"]
    }
  }

  # Allow producer/consumer roles to use key via SQS only
  statement {
    sid    = "AllowAppRolesUseKeyViaSQS"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = concat(var.producer_role_arns, var.consumer_role_arns)
    }

    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*",
      "kms:DescribeKey"
    ]
    resources = ["*"]

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["sqs.${data.aws_region.current.name}.amazonaws.com"]
    }
  }
}

resource "aws_kms_key" "sqs" {
  description             = "CMK for encrypting SQS queues"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.sqs_kms_key_policy.json
}

resource "aws_kms_alias" "sqs" {
  name          = "alias/${var.name_prefix}-sqs"
  target_key_id = aws_kms_key.sqs.key_id
}

############################
# Dead-letter queue
############################
resource "aws_sqs_queue" "dlq" {
  name                              = "${var.name_prefix}-dlq"
  kms_master_key_id                 = aws_kms_key.sqs.arn
  kms_data_key_reuse_period_seconds = 300

  # DLQ should usually retain longer for investigation/replay
  message_retention_seconds = var.dlq_message_retention_seconds
  visibility_timeout_seconds = var.visibility_timeout_seconds
  receive_wait_time_seconds  = 20
}

############################
# Main queue with redrive policy
############################
resource "aws_sqs_queue" "main" {
  name                              = "${var.name_prefix}-main"
  kms_master_key_id                 = aws_kms_key.sqs.arn
  kms_data_key_reuse_period_seconds = 300

  message_retention_seconds  = var.main_message_retention_seconds
  visibility_timeout_seconds = var.visibility_timeout_seconds
  receive_wait_time_seconds  = 20

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
}

# Restrict which source queues may use this DLQ
resource "aws_sqs_queue_redrive_allow_policy" "dlq_allow" {
  queue_url = aws_sqs_queue.dlq.id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.main.arn]
  })
}

############################
# Queue policies
############################
data "aws_iam_policy_document" "main_queue_policy" {
  # Least-privilege producer access
  statement {
    sid    = "AllowProducersToSend"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = var.producer_role_arns
    }

    actions = [
      "sqs:SendMessage",
      "sqs:SendMessageBatch",
      "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl"
    ]
    resources = [aws_sqs_queue.main.arn]
  }

  # Least-privilege consumer access
  statement {
    sid    = "AllowConsumersToReceiveAndDelete"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = var.consumer_role_arns
    }

    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:DeleteMessageBatch",
      "sqs:ChangeMessageVisibility",
      "sqs:ChangeMessageVisibilityBatch",
      "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl"
    ]
    resources = [aws_sqs_queue.main.arn]
  }

  # Enforce TLS/HTTPS-only
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.main.arn]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_sqs_queue_policy" "main" {
  queue_url = aws_sqs_queue.main.id
  policy    = data.aws_iam_policy_document.main_queue_policy.json
}

data "aws_iam_policy_document" "dlq_policy" {
  # Allow only SQS redrive from the main queue to send to DLQ
  statement {
    sid    = "AllowOnlyMainQueueRedrive"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["sqs.amazonaws.com"]
    }

    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.dlq.arn]

    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_sqs_queue.main.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  # Optional: consumers/operators who can inspect/process DLQ messages
  statement {
    sid    = "AllowConsumersToReadDLQ"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = var.consumer_role_arns
    }

    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:DeleteMessageBatch",
      "sqs:ChangeMessageVisibility",
      "sqs:ChangeMessageVisibilityBatch",
      "sqs:GetQueueAttributes",
      "sqs:GetQueueUrl"
    ]
    resources = [aws_sqs_queue.dlq.arn]
  }

  # Enforce TLS/HTTPS-only on DLQ
  statement {
    sid    = "DenyInsecureTransport"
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

resource "aws_sqs_queue_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  policy    = data.aws_iam_policy_document.dlq_policy.json
}

############################################
# outputs.tf
############################################
output "main_queue_url" {
  value = aws_sqs_queue.main.id
}

output "main_queue_arn" {
  value = aws_sqs_queue.main.arn
}

output "dlq_queue_url" {
  value = aws_sqs_queue.dlq.id
}

output "dlq_queue_arn" {
  value = aws_sqs_queue.dlq.arn
}
```

```hcl
############################################
# variables.tf
############################################
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix for queue names"
  type        = string
  default     = "app"
}

variable "producer_role_arns" {
  description = "IAM role ARNs allowed to send messages to the main queue"
  type        = list(string)
}

variable "consumer_role_arns" {
  description = "IAM role ARNs allowed to receive/delete messages from main queue and DLQ"
  type        = list(string)
}

variable "visibility_timeout_seconds" {
  description = "Visibility timeout for both queues"
  type        = number
  default     = 60
}

variable "main_message_retention_seconds" {
  description = "Main queue message retention (1 min to 14 days)"
  type        = number
  default     = 345600 # 4 days
}

variable "dlq_message_retention_seconds" {
  description = "DLQ message retention (usually longer than main queue)"
  type        = number
  default     = 1209600 # 14 days
}

variable "max_receive_count" {
  description = "How many receives before moving message to DLQ"
  type        = number
  default     = 5
}
```

If you want, I can also provide this as a reusable module (`modules/sqs_with_dlq`) with input validations and example usage.