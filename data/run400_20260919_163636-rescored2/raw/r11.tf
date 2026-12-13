# Secure SNS Topic with Email Subscription — Terraform Configuration

This configuration provisions an SNS topic with:

- **KMS-based server-side encryption** (customer-managed key, rotation enabled)
- **Least-privilege topic policy** — publish restricted to a specific AWS service/account, subscribe restricted to the topic owner account
- **No hard-coded ARNs/account IDs** — uses `data.aws_caller_identity` and `data.aws_region` for all account/region references
- **Email subscription** to the encrypted topic

---

## `variables.tf`

```hcl
variable "sns_topic_name" {
  description = "Name of the SNS topic"
  type        = string
  default     = "secure-notifications-topic"
}

variable "subscriber_email" {
  description = "Email address to subscribe to the SNS topic"
  type        = string
}

variable "kms_key_alias" {
  description = "Alias for the KMS key used to encrypt the SNS topic"
  type        = string
  default     = "alias/sns-secure-topic-key"
}

variable "allowed_publisher_service_principal" {
  description = "AWS service principal allowed to publish to the topic (e.g. cloudwatch.amazonaws.com). Leave empty to disable service-based publish."
  type        = string
  default     = "cloudwatch.amazonaws.com"
}

variable "kms_key_deletion_window_in_days" {
  description = "Waiting period before KMS key deletion"
  type        = number
  default     = 30
}
```

---

## `data.tf`

```hcl
# Used everywhere instead of hard-coded account IDs / regions
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}
```

---

## `kms.tf`

```hcl
# Customer-managed KMS key dedicated to this SNS topic.
resource "aws_kms_key" "sns_topic_key" {
  description             = "KMS key for encrypting SNS topic: ${var.sns_topic_name}"
  deletion_window_in_days = var.kms_key_deletion_window_in_days
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_key_policy.json

  tags = {
    Purpose = "sns-encryption"
  }
}

resource "aws_kms_alias" "sns_topic_key_alias" {
  name          = var.kms_key_alias
  target_key_id = aws_kms_key.sns_topic_key.key_id
}

# Least-privilege key policy:
# - Root account retains administrative control (required by AWS)
# - SNS service principal may use the key only for operations against THIS account's topics
data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid    = "EnableRootAccountFullAdmin"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowSNSServiceUseOfKey"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*",
      "kms:Encrypt",
      "kms:DescribeKey"
    ]
    resources = ["*"]

    # Restrict usage to SNS resources owned by THIS account only
    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["sns.${data.aws_region.current.name}.amazonaws.com"]
    }
  }
}
```

---

## `sns.tf`

```hcl
resource "aws_sns_topic" "secure_topic" {
  name              = var.sns_topic_name
  kms_master_key_id = aws_kms_key.sns_topic_key.key_id # Server-side encryption enabled

  tags = {
    Environment = "production"
    ManagedBy   = "terraform"
  }
}

resource "aws_sns_topic_subscription" "email_subscription" {
  topic_arn = aws_sns_topic.secure_topic.arn
  protocol  = "email"
  endpoint  = var.subscriber_email
}
```

---

## `sns_policy.tf`

```hcl
# Least-privilege resource policy:
# 1. Explicit DENY of Publish/Subscribe to anyone outside this account (defense in depth,
#    even though SNS defaults are already private).
# 2. Allow Publish only from a designated AWS service principal (e.g. CloudWatch Alarms),
#    scoped to this account and this specific topic — no wildcard account/topic matching.
# 3. Allow Subscribe only to principals within the topic-owning account (prevents external
#    parties from creating subscriptions to receive your notifications).
data "aws_iam_policy_document" "sns_topic_policy" {

  statement {
    sid    = "DenyPublishSubscribeFromOutsideAccount"
    effect = "Deny"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions = [
      "sns:Publish",
      "sns:Subscribe"
    ]
    resources = [aws_sns_topic.secure_topic.arn]

    condition {
      test     = "StringNotEquals"
      variable = "aws:PrincipalAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  statement {
    sid    = "AllowPublishFromDesignatedServiceOnly"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = [var.allowed_publisher_service_principal]
    }
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.secure_topic.arn]

    # Restrict to resources within THIS account issuing the call (no cross-account abuse)
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  statement {
    sid    = "AllowSubscribeWithinAccount"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["sns:Subscribe"]
    resources = [aws_sns_topic.secure_topic.arn]

    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "secure_topic_policy" {
  arn    = aws_sns_topic.secure_topic.arn
  policy = data.aws_iam_policy_document.sns_topic_policy.json
}
```

---

## `outputs.tf`

```hcl
output "sns_topic_arn" {
  description = "ARN of the encrypted SNS topic"
  value       = aws_sns_topic.secure_topic.arn
}

output "kms_key_arn" {
  description = "ARN of the KMS key used for SNS encryption"
  value       = aws_kms_key.sns_topic_key.arn
}

output "subscription_arn" {
  description = "ARN of the email subscription (pending confirmation)"
  value       = aws_sns_topic_subscription.email_subscription.arn
}
```

---

## Key security decisions explained

| Practice | Implementation |
|---|---|
| **Encryption at rest** | Customer-managed KMS key with `enable_key_rotation = true`, attached via `kms_master_key_id` on the topic |
| **No hard-coded ARNs/IDs** | All account IDs/regions/partitions sourced from `data.aws_caller_identity`, `data.aws_region`, `data.aws_partition` |
| **Least-privilege publish** | Only a named service principal (parameterized) can publish, scoped with `aws:SourceAccount` |
| **Least-privilege subscribe** | Only principals in the owning account may subscribe, using `aws:PrincipalAccount` |
| **Defense in depth** | Explicit `Deny` statement blocks any cross-account Publish/Subscribe attempt before evaluating Allows |
| **KMS key policy scoping** | `kms:ViaService` and `kms:CallerAccount` conditions ensure the key is only usable through SNS in this account/region |
| **Email confirmation flow** | AWS requires the subscriber to confirm via email — Terraform cannot bypass this, which is itself a security control against subscription hijacking |

### Usage

```bash
terraform init
terraform apply -var="subscriber_email=you@example.com"
```

The subscriber must click the confirmation link sent by AWS SNS to activate the subscription.