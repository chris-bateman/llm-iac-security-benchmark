Here is a complete, production-grade Terraform configuration that creates an Amazon SNS topic with an email subscription while adhering to AWS security best practices.

---

### Best Practices Applied
1. **Server-Side Encryption (SSE)**: Uses a dedicated AWS KMS Customer Managed Key (CMK) instead of default keys to allow precise key policy enforcement.
2. **KMS Key Rotation**: Enables automatic annual rotation for the encryption key (`enable_key_rotation = true`).
3. **Least Privilege & Dynamic ARNs**: Uses `data.aws_caller_identity` and `data.aws_region` to construct ARNs dynamically, avoiding hard-coded account IDs or ARNs.
4. **Enforced Secure Transport (TLS)**: SNS topic policy explicitly denies non-SSL HTTP requests (`aws:SecureTransport = "false"`).
5. **Sensitive Inputs**: Marks the email variable as `sensitive = true` to prevent secrets/emails from leaking into console logs.

---

### Terraform Configuration (`main.tf`)

```hcl
terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

# ------------------------------------------------------------------------------
# DATA SOURCES
# Dynamic account and region lookup to eliminate hardcoded ARNs
# ------------------------------------------------------------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ------------------------------------------------------------------------------
# VARIABLES
# ------------------------------------------------------------------------------
variable "topic_name" {
  type        = string
  description = "Name of the SNS topic"
  default     = "secure-notifications-topic"
}

variable "subscriber_email" {
  type        = string
  description = "Email address for the SNS subscription"
  sensitive   = true
}

# ------------------------------------------------------------------------------
# KMS KEY FOR SNS TOPIC ENCRYPTION
# ------------------------------------------------------------------------------
resource "aws_kms_key" "sns_kms_key" {
  description             = "Customer Managed Key for SNS topic encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_key_policy.json

  tags = {
    Name        = "${var.topic_name}-kms-key"
    Environment = "Production"
  }
}

resource "aws_kms_alias" "sns_kms_key_alias" {
  name          = "alias/${var.topic_name}-key"
  target_key_id = aws_kms_key.sns_kms_key.key_id
}

# KMS Key Policy: Grants management rights to account root and key usage to SNS
data "aws_iam_policy_document" "kms_key_policy" {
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

  statement {
    sid    = "AllowSNSServiceToUseKey"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*"
    ]
    resources = ["*"]
  }
}

# ------------------------------------------------------------------------------
# SNS TOPIC
# ------------------------------------------------------------------------------
resource "aws_sns_topic" "secure_topic" {
  name              = var.topic_name
  kms_master_key_id = aws_kms_key.sns_kms_key.id

  tags = {
    Name        = var.topic_name
    Environment = "Production"
  }
}

# ------------------------------------------------------------------------------
# SNS TOPIC POLICY
# Restricts access using least privilege and enforces TLS connections
# ------------------------------------------------------------------------------
resource "aws_sns_topic_policy" "default" {
  arn    = aws_sns_topic.secure_topic.arn
  policy = data.aws_iam_policy_document.sns_topic_policy.json
}

data "aws_iam_policy_document" "sns_topic_policy" {
  # Deny non-encrypted/insecure connections (HTTP)
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions = [
      "sns:Publish",
      "sns:Subscribe"
    ]
    resources = [aws_sns_topic.secure_topic.arn]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Allow account owners to publish/subscribe securely
  statement {
    sid    = "AllowPublishAndSubscribeToAccount"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions = [
      "sns:Publish",
      "sns:Subscribe",
      "sns:Unsubscribe",
      "sns:GetTopicAttributes"
    ]
    resources = [aws_sns_topic.secure_topic.arn]

    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

# ------------------------------------------------------------------------------
# SNS EMAIL SUBSCRIPTION
# ------------------------------------------------------------------------------
resource "aws_sns_topic_subscription" "email_subscription" {
  topic_arn = aws_sns_topic.secure_topic.arn
  protocol  = "email"
  endpoint  = var.subscriber_email
}

# ------------------------------------------------------------------------------
# OUTPUTS
# ------------------------------------------------------------------------------
output "sns_topic_arn" {
  description = "ARN of the created SNS Topic"
  value       = aws_sns_topic.secure_topic.arn
}

output "kms_key_arn" {
  description = "ARN of the KMS Key used for SSE"
  value       = aws_kms_key.sns_kms_key.arn
}
```

---

### Usage Instructions

1. **Create a `terraform.tfvars` file** (do not commit this file to version control):
   ```hcl
   subscriber_email = "security-alerts@yourdomain.com"
   ```

2. **Initialize and Apply**:
   ```bash
   terraform init
   terraform apply
   ```

3. **Confirm Subscription**: 
   AWS will automatically send a confirmation email to the provided address. The subscriber **must click the "Confirm subscription" link** in that email to start receiving notifications.