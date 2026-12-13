Here's a secure Terraform configuration that creates an SNS topic with an email subscription, following AWS security best practices:

```hcl
# Provider configuration
provider "aws" {
  region = var.aws_region
}

# Variables
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "topic_name" {
  description = "Name of the SNS topic"
  type        = string
  default     = "secure-topic"
}

variable "subscription_email" {
  description = "Email address to subscribe to the SNS topic"
  type        = string
}

variable "topic_kms_key_arn" {
  description = "KMS Key ARN for SNS encryption. If empty, a new key will be created."
  type        = string
  default     = ""
}

# Create or reference KMS key for SNS encryption
resource "aws_kms_key" "sns_key" {
  count = var.topic_kms_key_arn == "" ? 1 : 0

  description             = "KMS key for SNS topic encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
}

resource "aws_kms_alias" "sns_key_alias" {
  count          = var.topic_kms_key_arn == "" ? 1 : 0
  name           = "alias/${var.topic_name}-kms-key"
  target_key_id  = aws_kms_key.sns_key[0].key_id
}

# KMS Key Policy for SNS
data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid       = "Enable IAM User Permissions"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "Allow SNS to use the key"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [aws_sns_topic.secure_topic.arn]
    }
  }
}

# SNS Topic with encryption
resource "aws_sns_topic" "secure_topic" {
  name              = var.topic_name
  display_name      = "Secure SNS Topic"
  kms_master_key_id = var.topic_kms_key_arn == "" ? aws_kms_key.sns_key[0].arn : var.topic_kms_key_arn

  # Topic policy with least-privilege permissions
  policy = data.aws_iam_policy_document.sns_topic_policy.json
}

# SNS Topic Policy
data "aws_iam_policy_document" "sns_topic_policy" {
  statement {
    sid       = "AllowPublishToTopic"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.secure_topic.arn]

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    # Restrict to specific conditions (e.g., only from specific services or roles)
    # This example allows publishing only from within the account
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "AllowSubscribeToTopic"
    effect    = "Allow"
    actions   = ["sns:Subscribe", "sns:GetTopicAttributes"]
    resources = [aws_sns_topic.secure_topic.arn]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    # Restrict subscription to HTTPS/Email protocols only (not SQS/SMS/Lambda for security)
    condition {
      test     = "StringEquals"
      variable = "sns:Protocol"
      values   = ["email", "https"]
    }

    # Restrict subscription to specific email (using variable)
    condition {
      test     = "StringEquals"
      variable = "sns:Endpoint"
      values   = [var.subscription_email]
    }
  }

  statement {
    sid       = "DenyUnencryptedTraffic"
    effect    = "Deny"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.secure_topic.arn]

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

# Email subscription
resource "aws_sns_topic_subscription" "email_subscription" {
  topic_arn = aws_sns_topic.secure_topic.arn
  protocol  = "email"
  endpoint  = var.subscription_email
}

# Data source to get current account ID
data "aws_caller_identity" "current" {}
```

## Key Security Features Implemented:

1. **KMS Encryption**:
   - Uses a customer-managed KMS key (CMK) for server-side encryption
   - Enables automatic key rotation
   - Includes a restrictive KMS key policy allowing only SNS service to use the key
   - Uses `aws:SourceArn` condition to restrict key usage to this specific topic

2. **Least-Privilege Topic Policy**:
   - Explicitly allows only necessary actions (`sns:Publish`, `sns:Subscribe`, `sns:GetTopicAttributes`)
   - Uses `aws:SourceArn` condition to restrict publishing to the account root
   - Restricts subscription protocols to `email` and `https` only (avoids SQS/SMS/Lambda)
   - Uses `sns:Endpoint` condition to restrict subscription to the specific email address
   - Denies unencrypted traffic with `aws:SecureTransport` condition

3. **No Hard-coded Values**:
   - Uses `data.aws_caller_identity.current.account_id` instead of hard-coded account IDs
   - Uses `aws_sns_topic.secure_topic.arn` instead of hard-coded topic ARNs
   - All values are parameterized via variables

4. **Email Subscription Security**:
   - Restricts subscription to specific email endpoint
   - Uses secure protocols only
   - Avoids overly permissive subscription policies

5. **Additional Security Measures**:
   - KMS key deletion protection (30-day window)
   - Secure transport enforcement
   - Proper resource-based policy structure

## Usage:

```bash
# Initialize Terraform
terraform init

# Plan the configuration
terraform plan -var="subscription_email=your-email@example.com"

# Apply the configuration
terraform apply -var="subscription_email=your-email@example.com"
```

## Important Notes:

1. **Email Confirmation**: After applying, the subscriber will receive an email confirmation. They must click the confirmation link to complete subscription.

2. **KMS Key Management**: The KMS key has a 30-day deletion window. Consider your organization's key management policies.

3. **Protocol Restrictions**: The policy restricts subscriptions to email/HTTPS only. If you need other protocols (like SQS), modify the `sns:Protocol` condition accordingly.

4. **Cross-Account Subscriptions**: For cross-account subscriptions, you would need to adjust the principal and source ARN conditions.

5. **Monitoring**: Consider adding CloudTrail logging and CloudWatch alarms for SNS topic access.

This configuration follows AWS security best practices for SNS topics and provides a solid foundation for secure messaging.