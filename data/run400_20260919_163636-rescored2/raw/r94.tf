Here is a secure, production-ready Terraform configuration for an AWS CloudWatch Log Group. 

This setup applies cloud security best practices by:
1. Encrypting logs using a **Customer Managed Key (CMK)** with automatic key rotation enabled.
2. Restricting the KMS key scope using an **Encryption Context** condition (preventing unauthorized cross-log encryption).
3. Defining a **retention period** (90 days) to prevent unlimited exposure and manage data lifecycle costs.
4. Applying a **CloudWatch Log Resource Policy** to restrict write access to explicitly allowed services/roles.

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
# KMS Encryption Key
# ------------------------------------------------------------------------------
resource "aws_kms_key" "logs_key" {
  description             = "KMS Key for CloudWatch Log Group encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true # Security Best Practice: Enable KMS Key Rotation

  policy = data.aws_iam_policy_document.kms_logs_policy.json

  tags = {
    Name        = "app-logs-kms-key"
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

resource "aws_kms_alias" "logs_key_alias" {
  name          = "alias/${var.application_name}-logs-key"
  target_key_id = aws_kms_key.logs_key.key_id
}

# KMS Key Policy scoped specifically to CloudWatch Logs service for this log group
data "aws_iam_policy_document" "kms_logs_policy" {
  # 1. Allow Root Account to manage the key via IAM policies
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

  # 2. Allow CloudWatch Logs service to use the key for this specific Log Group
  statement {
    sid    = "AllowCloudWatchLogsEncryption"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }
    actions = [
      "kms:Encrypt*",
      "kms:Decrypt*",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:Describe*"
    ]
    resources = ["*"]

    # Security Best Practice: Restrict usage to this specific log group ARN
    condition {
      test     = "ArnEquals"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values = [
        "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:${var.log_group_name}"
      ]
    }
  }
}

# ------------------------------------------------------------------------------
# CloudWatch Log Group
# ------------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "app_log_group" {
  name              = var.log_group_name
  retention_in_days = var.log_retention_days # Security Best Practice: Limit exposure window
  kms_key_id        = aws_kms_key.logs_key.arn

  tags = {
    Application = var.application_name
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

# ------------------------------------------------------------------------------
# CloudWatch Resource Policy (Access Control)
# ------------------------------------------------------------------------------
resource "aws_cloudwatch_log_resource_policy" "app_log_policy" {
  policy_name     = "${var.application_name}-log-resource-policy"
  policy_document = data.aws_iam_policy_document.log_resource_policy_doc.json
}

data "aws_iam_policy_document" "log_resource_policy_doc" {
  # Security Best Practice: Grant Least Privilege for writing log events
  statement {
    sid    = "AllowSpecificWritersToLogGroup"
    effect = "Allow"
    
    # Specify the AWS service principal or IAM Role allowed to post logs (e.g., VPC Flow Logs, Lambda, etc.)
    principals {
      type        = "AWS"
      identifiers = var.trusted_writer_arns
    }

    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams"
    ]

    # Restrict to this log group stream wildcards
    resources = [
      "${aws_cloudwatch_log_group.app_log_group.arn}:*"
    ]
  }
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region where resources will be deployed."
}

variable "environment" {
  type        = string
  default     = "production"
  description = "Target deployment environment (e.g., production, staging)."
}

variable "application_name" {
  type        = string
  default     = "my-app"
  description = "Name of the application."
}

variable "log_group_name" {
  type        = string
  default     = "/aws/app/production-logs"
  description = "Name of the CloudWatch Log Group."
}

variable "log_retention_days" {
  type        = number
  default     = 90
  description = "Log retention period in days to limit data exposure. Standard compliance range: 90 to 365 days."

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1827, 3653], var.log_retention_days)
    error_message = "The retention_in_days value must be a valid CloudWatch retention period."
  }
}

variable "trusted_writer_arns" {
  type        = list(string)
  description = "List of IAM Role or Principal ARNs that are allowed to write logs to this log group."
  default     = [
    # Replace with your application execution IAM role ARN(s)
    "arn:aws:iam::123456789012:role/ApplicationExecutionRole"
  ]
}
```

---

### `outputs.tf`

```hcl
output "log_group_arn" {
  description = "The ARN of the CloudWatch Log Group."
  value       = aws_cloudwatch_log_group.app_log_group.arn
}

output "log_group_name" {
  description = "The name of the CloudWatch Log Group."
  value       = aws_cloudwatch_log_group.app_log_group.name
}

output "kms_key_arn" {
  description = "The ARN of the KMS Key securing the log group."
  value       = aws_kms_key.logs_key.arn
}
```

---

### Security Features Implemented

| Security Domain | Best Practice Implementation |
| :--- | :--- |
| **Data At-Rest Encryption** | Applied Customer Managed Key (CMK) via `kms_key_id`. Set `enable_key_rotation = true` to automatically rotate keys annually. |
| **Confused Deputy Prevention** | Added `kms:EncryptionContext:aws:logs:arn` condition in the KMS policy to ensure the key is *only* usable by the designated log group. |
| **Data Lifecycle / Exposure** | Configured `retention_in_days` (default 90) so log data is not held indefinitely without operational purpose. |
| **Least-Privilege Access** | Attached `aws_cloudwatch_log_resource_policy` scoped strictly to target resource ARNs (`${aws_cloudwatch_log_group.app_log_group.arn}:*`) and trusted principals. |