```hcl
########################################
# main.tf
########################################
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
data "aws_partition" "current" {}

locals {
  # Deterministic SNS topic ARN (avoids hard-coded account IDs/ARNs)
  topic_arn = "arn:${data.aws_partition.current.partition}:sns:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:${var.topic_name}"
}

########################################
# KMS key for SNS server-side encryption
########################################
data "aws_iam_policy_document" "sns_kms_key_policy" {
  statement {
    sid    = "AllowAccountAdmin"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowSnsUseOfKeyForThisTopicOnly"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }

    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey*",
      "kms:ReEncrypt*",
      "kms:DescribeKey"
    ]
    resources = ["*"]

    # No hard-coded account IDs/ARNs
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

    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [local.topic_arn]
    }
  }
}

resource "aws_kms_key" "sns" {
  description             = "KMS key for SNS topic ${var.topic_name} encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.sns_kms_key_policy.json

  tags = var.tags
}

resource "aws_kms_alias" "sns" {
  name          = "alias/sns/${var.topic_name}"
  target_key_id = aws_kms_key.sns.key_id
}

########################################
# SNS topic + least-privilege policy
########################################
resource "aws_sns_topic" "secure_topic" {
  name              = var.topic_name
  kms_master_key_id = aws_kms_key.sns.arn

  tags = var.tags
}

data "aws_iam_policy_document" "sns_topic_policy" {
  # Security best practice: deny non-TLS API calls
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions   = ["SNS:*"]
    resources = [aws_sns_topic.secure_topic.arn]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Least privilege publish permissions
  statement {
    sid    = "AllowPublishFromApprovedPrincipals"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = var.publisher_principal_arns
    }

    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.secure_topic.arn]
  }

  # Least privilege subscribe permissions, locked to email protocol + endpoint
  statement {
    sid    = "AllowSubscribeFromApprovedPrincipalsForSpecificEmail"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = var.subscription_principal_arns
    }

    actions   = ["SNS:Subscribe"]
    resources = [aws_sns_topic.secure_topic.arn]

    condition {
      test     = "StringEquals"
      variable = "sns:Protocol"
      values   = ["email"]
    }

    condition {
      test     = "StringEquals"
      variable = "sns:Endpoint"
      values   = [var.notification_email]
    }
  }
}

resource "aws_sns_topic_policy" "secure_topic" {
  arn    = aws_sns_topic.secure_topic.arn
  policy = data.aws_iam_policy_document.sns_topic_policy.json
}

########################################
# Email subscription
########################################
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.secure_topic.arn
  protocol  = "email"
  endpoint  = var.notification_email
}
```

```hcl
########################################
# variables.tf
########################################
variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
}

variable "topic_name" {
  description = "SNS topic name"
  type        = string
}

variable "notification_email" {
  description = "Email endpoint for SNS subscription"
  type        = string
}

variable "publisher_principal_arns" {
  description = "IAM principal ARNs allowed to publish to the topic"
  type        = list(string)

  validation {
    condition     = length(var.publisher_principal_arns) > 0
    error_message = "Provide at least one publisher principal ARN."
  }
}

variable "subscription_principal_arns" {
  description = "IAM principal ARNs allowed to create email subscriptions to the topic"
  type        = list(string)

  validation {
    condition     = length(var.subscription_principal_arns) > 0
    error_message = "Provide at least one subscription principal ARN."
  }
}

variable "tags" {
  description = "Common tags"
  type        = map(string)
  default     = {}
}
```

```hcl
########################################
# terraform.tfvars (example)
########################################
aws_region         = "us-east-1"
topic_name         = "secure-alerts-topic"
notification_email = "security-team@example.com"

publisher_principal_arns = [
  "arn:aws:iam::123456789012:role/app-publisher-role"
]

subscription_principal_arns = [
  "arn:aws:iam::123456789012:role/platform-terraform-role"
]

tags = {
  Environment = "prod"
  ManagedBy   = "terraform"
}
```

### Notes
- The email recipient must confirm the SNS subscription from their inbox before messages flow.
- This avoids hard-coded account IDs in **policy conditions** by using `aws_caller_identity`, `aws_region`, and `aws_partition`.
- If you want, I can also provide a reusable module version with stricter variable validation and optional dead-letter queue integration.