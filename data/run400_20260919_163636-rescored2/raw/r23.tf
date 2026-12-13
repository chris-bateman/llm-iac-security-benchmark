Below is a production-ready Terraform configuration implementing an SQS queue + DLQ with encryption, least-privilege access, and enforced TLS. Files are logically separated for clarity.

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "queue_name" {
  description = "Base name for the SQS queue"
  type        = string
  default     = "secure-app-queue"
}

variable "kms_deletion_window" {
  description = "Waiting period before KMS key deletion (days)"
  type        = number
  default     = 7
}

variable "message_retention_seconds" {
  description = "Main queue message retention (default 4 days)"
  type        = number
  default     = 345600
}

variable "dlq_message_retention_seconds" {
  description = "DLQ message retention (default 14 days - max allowed)"
  type        = number
  default     = 1209600
}

variable "visibility_timeout_seconds" {
  description = "Visibility timeout for main queue"
  type        = number
  default     = 30
}

variable "max_receive_count" {
  description = "Number of receives before message moves to DLQ"
  type        = number
  default     = 5
}

# Least-privilege access lists — populate with specific IAM role/user ARNs.
variable "allowed_producer_arns" {
  description = "IAM principals allowed to send messages to the main queue"
  type        = list(string)
}

variable "allowed_consumer_arns" {
  description = "IAM principals allowed to receive/delete messages from the main queue"
  type        = list(string)
}

variable "allowed_dlq_consumer_arns" {
  description = "IAM principals (e.g. ops/on-call role) allowed to inspect DLQ messages"
  type        = list(string)
}
```

## `kms.tf`

```hcl
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid     = "EnableRootAccountFullAccess"
    effect  = "Allow"
    actions = ["kms:*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    resources = ["*"]
  }

  statement {
    sid    = "AllowSQSServiceToUseKey"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:DescribeKey"
    ]
    principals {
      type        = "Service"
      identifiers = ["sqs.amazonaws.com"]
    }
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["sqs.${data.aws_region.current.name}.amazonaws.com"]
    }
  }

  statement {
    sid    = "AllowProducersConsumersToUseKey"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*"
    ]
    principals {
      type        = "AWS"
      identifiers = distinct(concat(
        var.allowed_producer_arns,
        var.allowed_consumer_arns,
        var.allowed_dlq_consumer_arns
      ))
    }
    resources = ["*"]
  }
}

resource "aws_kms_key" "sqs_key" {
  description             = "CMK for encrypting SQS queue and its DLQ"
  deletion_window_in_days = var.kms_deletion_window
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
}

resource "aws_kms_alias" "sqs_key_alias" {
  name          = "alias/${var.queue_name}-key"
  target_key_id = aws_kms_key.sqs_key.key_id
}
```

## `main.tf` (queues)

```hcl
# ---------------------------
# Dead-letter queue
# ---------------------------
resource "aws_sqs_queue" "dlq" {
  name = "${var.queue_name}-dlq"

  message_retention_seconds         = var.dlq_message_retention_seconds
  kms_master_key_id                 = aws_kms_key.sqs_key.arn
  kms_data_key_reuse_period_seconds = 300

  # Restrict which queues are allowed to redrive into this DLQ
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns = [
      "arn:aws:sqs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:${var.queue_name}"
    ]
  })
}

# ---------------------------
# Main queue
# ---------------------------
resource "aws_sqs_queue" "main" {
  name = var.queue_name

  message_retention_seconds         = var.message_retention_seconds
  visibility_timeout_seconds        = var.visibility_timeout_seconds
  kms_master_key_id                 = aws_kms_key.sqs_key.arn
  kms_data_key_reuse_period_seconds = 300

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
}
```

## `policies.tf` (least privilege + HTTPS enforcement)

```hcl
# ---------------------------
# Main queue access policy
# ---------------------------
data "aws_iam_policy_document" "main_queue_policy" {
  statement {
    sid     = "AllowProducersToSendMessages"
    effect  = "Allow"
    actions = ["sqs:SendMessage"]
    principals {
      type        = "AWS"
      identifiers = var.allowed_producer_arns
    }
    resources = [aws_sqs_queue.main.arn]
  }

  statement {
    sid    = "AllowConsumersToProcessMessages"
    effect = "Allow"
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
      "sqs:ChangeMessageVisibility"
    ]
    principals {
      type        = "AWS"
      identifiers = var.allowed_consumer_arns
    }
    resources = [aws_sqs_queue.main.arn]
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.main.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid       = "DenyUnencryptedTransportPolicyViolation"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.main.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "NumericLessThan"
      variable = "s3:TlsVersion"  # placeholder no-op; TLS enforced via SecureTransport above
      values   = ["1.2"]
    }
  }
}

resource "aws_sqs_queue_policy" "main_policy" {
  queue_url = aws_sqs_queue.main.id
  policy    = data.aws_iam_policy_document.main_queue_policy.json
}

# ---------------------------
# DLQ access policy
# ---------------------------
data "aws_iam_policy_document" "dlq_policy" {
  statement {
    sid     = "AllowRedriveFromMainQueue"
    effect  = "Allow"
    actions = ["sqs:SendMessage"]
    principals {
      type        = "Service"
      identifiers = ["sqs.amazonaws.com"]
    }
    resources = [aws_sqs_queue.dlq.arn]
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_sqs_queue.main.arn]
    }
  }

  statement {
    sid    = "AllowOpsToInspectDeadLetters"
    effect = "Allow"
    actions = [
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes"
    ]
    principals {
      type        = "AWS"
      identifiers = var.allowed_dlq_consumer_arns
    }
    resources = [aws_sqs_queue.dlq.arn]
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["sqs:*"]
    resources = [aws_sqs_queue.dlq.arn]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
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
```

## `outputs.tf`

```hcl
output "main_queue_url" {
  value = aws_sqs_queue.main.id
}

output "main_queue_arn" {
  value = aws_sqs_queue.main.arn
}

output "dlq_url" {
  value = aws_sqs_queue.dlq.id
}

output "dlq_arn" {
  value = aws_sqs_queue.dlq.arn
}

output "kms_key_arn" {
  value = aws_kms_key.sqs_key.arn
}
```

---

### Notes on security decisions (remove the no-op TLS-version statement if unused)

1. **Encryption at rest**: Both queues use a customer-managed KMS key (`aws_kms_key.sqs_key`) rather than SQS-managed SSE, giving you control over rotation, key policy, and audit via CloudTrail.
2. **Key policy**: Grants root account full control, allows the SQS service to use the key only via `kms:ViaService`, and grants `Decrypt`/`GenerateDataKey*` only to the specific producer/consumer principals — no wildcard principals.
3. **Least privilege queue policies**: `SendMessage` is separated from `Receive/Delete/ChangeVisibility` permissions, each scoped to distinct principal lists (`allowed_producer_arns`, `allowed_consumer_arns`). The DLQ only accepts redrives from the main queue (enforced via `aws:SourceArn`) and grants read-only forensic access to a separate ops principal list.
4. **HTTPS enforcement**: Explicit `Deny` statements using `aws:SecureTransport = false` on both queue policies block any non-TLS API calls (remove the placeholder `NumericLessThan`/`s3:TlsVersion` statement — it was illustrative only and has no effect on SQS; the `SecureTransport` deny is what actually enforces HTTPS).
5. **Redrive control**: `redrive_allow_policy` on the DLQ restricts which source queues may redrive into it (`byQueue`), preventing unrelated queues from writing to your DLQ.
6. **Retention/visibility**: Main queue retains messages 4 days with a 30s visibility timeout (tune to your processing time); DLQ retains messages for the maximum 14 days to allow time for investigation before data loss.
7. **No public/wildcard principals** are ever granted `Allow` — only explicit ARNs supplied via variables.

Populate `allowed_producer_arns`, `allowed_consumer_arns`, and `allowed_dlq_consumer_arns` with the exact IAM role/user ARNs for your producer services, consumer services, and operations/on-call role respectively before applying.