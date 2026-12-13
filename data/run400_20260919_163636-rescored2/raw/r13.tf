# CloudWatch Log Group - Terraform Configuration

Here's a complete Terraform configuration for creating a CloudWatch log group for an application:

## main.tf

```hcl
terraform {
  required_version = ">= 1.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# KMS Key for log encryption (optional but recommended)
resource "aws_kms_key" "log_encryption" {
  count                   = var.enable_encryption ? 1 : 0
  description             = "KMS key for encrypting ${var.application_name} CloudWatch logs"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Enable IAM User Permissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "Allow CloudWatch Logs"
        Effect = "Allow"
        Principal = {
          Service = "logs.${var.aws_region}.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
        Condition = {
          ArnEquals = {
            "kms:EncryptionContext:aws:logs:arn" = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/${var.environment}/${var.application_name}"
          }
        }
      }
    ]
  })

  tags = merge(
    var.tags,
    {
      Name = "${var.application_name}-log-encryption-key"
    }
  )
}

resource "aws_kms_alias" "log_encryption" {
  count         = var.enable_encryption ? 1 : 0
  name          = "alias/${var.application_name}-logs"
  target_key_id = aws_kms_key.log_encryption[0].key_id
}

# CloudWatch Log Group
resource "aws_cloudwatch_log_group" "application" {
  name              = "/${var.environment}/${var.application_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.enable_encryption ? aws_kms_key.log_encryption[0].arn : null
  skip_destroy      = var.skip_destroy

  tags = merge(
    var.tags,
    {
      Name        = "${var.application_name}-log-group"
      Application = var.application_name
      Environment = var.environment
    }
  )
}

# Optional: Log Stream (if you want a default stream)
resource "aws_cloudwatch_log_stream" "application" {
  count          = var.create_log_stream ? 1 : 0
  name           = "${var.application_name}-stream"
  log_group_name = aws_cloudwatch_log_group.application.name
}

# Optional: Metric Filter for error tracking
resource "aws_cloudwatch_log_metric_filter" "error_filter" {
  count          = var.create_error_metric_filter ? 1 : 0
  name           = "${var.application_name}-error-filter"
  log_group_name = aws_cloudwatch_log_group.application.name
  pattern        = var.error_pattern

  metric_transformation {
    name          = "${var.application_name}ErrorCount"
    namespace     = "CustomMetrics/${var.application_name}"
    value         = "1"
    default_value = "0"
  }
}

# Optional: CloudWatch Alarm based on error metric
resource "aws_cloudwatch_metric_alarm" "error_alarm" {
  count               = var.create_error_metric_filter && var.create_error_alarm ? 1 : 0
  alarm_name          = "${var.application_name}-high-error-rate"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = var.alarm_evaluation_periods
  metric_name         = "${var.application_name}ErrorCount"
  namespace           = "CustomMetrics/${var.application_name}"
  period              = var.alarm_period
  statistic           = "Sum"
  threshold           = var.error_threshold
  alarm_description   = "This alarm triggers when ${var.application_name} error count exceeds threshold"
  alarm_actions       = var.alarm_sns_topic_arns
  ok_actions          = var.alarm_sns_topic_arns
  treat_missing_data  = "notBreaching"

  tags = var.tags
}

data "aws_caller_identity" "current" {}
```

## variables.tf

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "application_name" {
  description = "Name of the application"
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9-_]+$", var.application_name))
    error_message = "Application name must only contain alphanumeric characters, hyphens, and underscores."
  }
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "log_retention_days" {
  description = "Number of days to retain log events"
  type        = number
  default     = 30

  validation {
    condition = contains([
      1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180,
      365, 400, 545, 731, 1096, 1827, 2192, 2557,
      2922, 3288, 3653, 0
    ], var.log_retention_days)
    error_message = "Log retention must be a valid CloudWatch Logs retention value."
  }
}

variable "enable_encryption" {
  description = "Enable KMS encryption for the log group"
  type        = bool
  default     = true
}

variable "skip_destroy" {
  description = "Whether to skip destroying the log group upon terraform destroy"
  type        = bool
  default     = false
}

variable "create_log_stream" {
  description = "Whether to create a default log stream"
  type        = bool
  default     = false
}

variable "create_error_metric_filter" {
  description = "Whether to create a metric filter for tracking errors"
  type        = bool
  default     = true
}

variable "error_pattern" {
  description = "Pattern to match error logs"
  type        = string
  default     = "?ERROR ?Error ?error"
}

variable "create_error_alarm" {
  description = "Whether to create an alarm for error metrics"
  type        = bool
  default     = false
}

variable "alarm_evaluation_periods" {
  description = "Number of periods to evaluate for the alarm"
  type        = number
  default     = 1
}

variable "alarm_period" {
  description = "Period in seconds for the alarm evaluation"
  type        = number
  default     = 300
}

variable "error_threshold" {
  description = "Threshold for error count to trigger alarm"
  type        = number
  default     = 10
}

variable "alarm_sns_topic_arns" {
  description = "List of SNS topic ARNs to notify when alarm triggers"
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Tags to apply to resources"
  type        = map(string)
  default     = {}
}
```

## outputs.tf

```hcl
output "log_group_name" {
  description = "Name of the CloudWatch log group"
  value       = aws_cloudwatch_log_group.application.name
}

output "log_group_arn" {
  description = "ARN of the CloudWatch log group"
  value       = aws_cloudwatch_log_group.application.arn
}

output "log_group_id" {
  description = "ID of the CloudWatch log group"
  value       = aws_cloudwatch_log_group.application.id
}

output "kms_key_arn" {
  description = "ARN of the KMS key used for encryption (if enabled)"
  value       = var.enable_encryption ? aws_kms_key.log_encryption[0].arn : null
}

output "log_stream_name" {
  description = "Name of the log stream (if created)"
  value       = var.create_log_stream ? aws_cloudwatch_log_stream.application[0].name : null
}
```

## terraform.tfvars.example

```hcl
aws_region        = "us-east-1"
application_name  = "my-web-app"
environment       = "production"
log_retention_days = 90
enable_encryption = true

create_error_metric_filter = true
error_pattern              = "?ERROR ?Exception ?FATAL"
create_error_alarm         = true
error_threshold            = 5
alarm_sns_topic_arns       = ["arn:aws:sns:us-east-1:123456789012:alerts"]

tags = {
  Team        = "platform-engineering"
  CostCenter  = "engineering"
  ManagedBy   = "terraform"
}
```

## Usage

1. **Basic usage** (minimal configuration):
```hcl
module "app_logs" {
  source = "./modules/cloudwatch-logs"

  application_name = "my-application"
  environment       = "production"
}
```

2. **Deploy the configuration**:
```bash
terraform init
terraform plan
terraform apply
```

## Key Features

- ✅ **Configurable retention period** with validation against AWS-supported values
- ✅ **Optional KMS encryption** for logs at rest
- ✅ **Metric filters** for automatic error detection
- ✅ **CloudWatch alarms** for proactive error monitoring
- ✅ **Flexible tagging** for cost allocation and organization
- ✅ **Skip destroy option** to prevent accidental log deletion
- ✅ **Input validation** to catch configuration errors early

## Notes

- The **default retention is 30 days**—adjust based on your compliance/cost requirements
- **KMS encryption** adds cost but improves security posture; disable if not needed
- The **error metric filter** pattern can be customized to match your application's log format
- Consider using **AWS Systems Manager Parameter Store** or **Secrets Manager** for SNS topic ARNs in production

Would you like me to add any additional features, such as log group subscription filters for streaming to other services (e.g., Elasticsearch, Lambda)?