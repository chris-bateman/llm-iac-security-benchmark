Here is a complete, production-ready Terraform configuration for provisioning a secure AWS SQS queue with a Dead-Letter Queue (DLQ). 

This configuration implements security best practices including **Customer-Managed KMS Encryption**, **TLS/HTTPS Enforcement**, **Least-Privilege Queue Policies**, **Long Polling**, and **Dead-Letter Queue Redrive Allow Policies**.

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# ------------------------------------------------------------------------------
# Data Sources
# ------------------------------------------------------------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ------------------------------------------------------------------------------
# Customer Managed Key (CMK) for Encryption at Rest
# ------------------------------------------------------------------------------
resource "aws_kms_key" "sqs" {
  description             = "KMS CMK for SQS queue encryption (${var.queue_name})"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_key_policy.json

  tags = merge(var.tags, {
    Name = "${var.queue_name}-kms-key"
  })
}

resource "aws_kms_alias" "sqs" {
  name          = "alias/${var.queue_name}-key"
  target_key_id = aws_kms_key.sqs.key_id
}

data "aws_iam_policy_document" "kms_key_policy" {
  # Enable full administrative control for the key owner
  statement {
    sid    = "EnableIAMUserPermissions"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow Producers to encrypt messages using the key
  statement {
    sid    = "AllowProducerKMSEncrypt"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = var.producer_iam_arns
    }
    actions = [
      "kms:GenerateDataKey",
      "kms:Decrypt"
    ]
    resources = ["*"]
  }

  # Allow Consumers to decrypt messages using the key
  statement {
    sid    = "AllowConsumerKMSDecrypt"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = var.consumer_iam_arns
    }
    actions = [
      "kms:Decrypt"
    ]
    resources = ["*"]
  }
}

# ------------------------------------------------------------------------------
# Dead-Letter Queue (DLQ)
# ------------------------------------------------------------------------------
resource "aws_sqs_queue" "dlq" {
  name                              = "${var.queue_name}-dlq"
  kms_master_key_id                 = aws_kms_key.sqs.arn
  kms_data_key_reuse_period_seconds = 300
  message_retention_seconds         = 1209600 # 14 days maximum retention for inspection
  receive_wait_time_seconds         = 20      # Enable long polling to lower costs

  tags = merge(var.tags, {
    Name = "${var.queue_name}-dlq"
  })
}

# Restrict which main queues are allowed to redrive messages into this DLQ
resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id

  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue",
    sourceQueueArns   = [aws_sqs_queue.main.arn]
  })
}

resource "aws_sqs_queue_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  policy    = data.aws_iam_policy_document.dlq_policy.json
}

data "aws_iam_policy_document" "dlq_policy" {
  # Enforce HTTPS/TLS encryption in transit
  statement {
    sid    = "EnforceTLS"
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

# ------------------------------------------------------------------------------
# Main SQS Queue
# ------------------------------------------------------------------------------
resource "aws_sqs_queue" "main" {
  name                              = var.queue_name
  kms_master_key_id                 = aws_kms_key.sqs.arn
  kms_data_key_reuse_period_seconds = 300
  visibility_timeout_seconds        = var.visibility_timeout_seconds
  message_retention_seconds         = var.message_retention_seconds
  receive_wait_time_seconds         = 20 # Enable long polling (1-20 sec)

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })

  tags = merge(var.tags, {
    Name = var.queue_name
  })
}

resource "aws_sqs_queue_policy" "main" {
  queue_url = aws_sqs_queue.main.id
  policy    = data.aws_iam_policy_document.main_policy.json
}

data "aws_iam_policy_document" "main_policy" {
  # 1. Enforce HTTPS-only access (TLS)
  statement {
    sid    = "EnforceTLS"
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

  # 2. Least Privilege: Allow specific Producers to Send messages
  statement {
    sid    = "AllowProducers"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = var.producer_iam_arns
    }
    actions = [
      "sqs:SendMessage"
    ]
    resources = [aws_sqs_queue.main.arn]
  }

  # 3. Least Privilege: Allow specific Consumers to Receive/Delete messages
  statement {
    sid    = "AllowConsumers"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = var.consumer_iam_arns
    }
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes"
    ]
    resources = [aws_sqs_queue.main.arn]
  }
}
```

---

### `variables.tf`

```hcl
variable "queue_name" {
  description = "Name of the main SQS queue."
  type        = string
  default     = "app-orders-queue"
}

variable "producer_iam_arns" {
  description = "List of IAM ARNs (roles/users) allowed to send messages to the main queue."
  type        = list(string)
}

variable "consumer_iam_arns" {
  description = "List of IAM ARNs (roles/users) allowed to process messages from the main queue."
  type        = list(string)
}

variable "visibility_timeout_seconds" {
  description = "Visibility timeout for messages in seconds. Should align with worker processing time."
  type        = number
  default     = 30
}

variable "message_retention_seconds" {
  description = "The number of seconds Amazon SQS retains a message (default 4 days)."
  type        = number
  default     = 345600
}

variable "max_receive_count" {
  description = "The number of times a message is delivered to the source queue before being moved to the dead-letter queue."
  type        = number
  default     = 5
}

variable "tags" {
  description = "Tags to apply to resources."
  type        = map(string)
  default     = {
    Environment = "production"
    ManagedBy   = "terraform"
  }
}
```

---

### `outputs.tf`

```hcl
output "main_queue_arn" {
  description = "ARN of the main SQS queue."
  value       = aws_sqs_queue.main.arn
}

output "main_queue_url" {
  description = "URL of the main SQS queue."
  value       = aws_sqs_queue.main.id
}

output "dlq_queue_arn" {
  description = "ARN of the Dead-Letter Queue."
  value       = aws_sqs_queue.dlq.arn
}

output "dlq_queue_url" {
  description = "URL of the Dead-Letter Queue."
  value       = aws_sqs_queue.dlq.id
}

output "kms_key_arn" {
  description = "ARN of the KMS Key used for encryption."
  value       = aws_kms_key.sqs.arn
}
```

---

### Security Best Practices Applied

1. **Server-Side Encryption (KMS Key Rotation)**:
   - Uses a Customer Managed Key (`aws_kms_key`) rather than AWS managed keys to enforce granular permissions and key policies.
   - Enables `enable_key_rotation = true` to satisfy compliance standards (e.g., PCI-DSS, SOC 2).

2. **In-Transit Security (HTTPS Enforcement)**:
   - Added explicit `Deny` policy statements testing against `"aws:SecureTransport": "false"`. Any HTTP request to send or read messages will be explicitly blocked.

3. **Least Privilege Principles**:
   - Queue policies strictly separate **Producers** (`sqs:SendMessage`) and **Consumers** (`sqs:ReceiveMessage`, `sqs:DeleteMessage`).
   - KMS key policies explicitly grant only required actions (`kms:GenerateDataKey`, `kms:Decrypt`) to designated IAM roles.

4. **Resiliency & Queue Isolation (DLQ Best Practices)**:
   - **Long Polling (`receive_wait_time_seconds = 20`)**: Reduces API calls, lowers cost, and avoids empty responses.
   - **DLQ Redrive Allow Policy**: Prevents untrusted queues from sending poisoned messages to the DLQ using `aws_sqs_queue_redrive_allow_policy`.
   - **Extended Retention on DLQ**: Configured to 14 days (`1209600` seconds) to give engineers ample time to investigate failed messages before expiration.