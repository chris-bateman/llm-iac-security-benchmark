Here is a complete, production-ready Terraform configuration that meets all your specified requirements and best practices.

### Terraform Configuration

```hcl
# ==============================================================================
# Terraform & Provider Configuration
# ==============================================================================

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pinned to AWS Provider version 5.x
    }
  }
}

provider "aws" {
  region = var.aws_region

  # Global default tags applied to all taggable resources
  default_tags {
    tags = {
      Environment = var.environment
      Project     = var.project_name
      ManagedBy   = "Terraform"
    }
  }
}

# ==============================================================================
# Input Variables
# ==============================================================================

variable "aws_region" {
  type        = string
  description = "AWS Region to deploy resources into."
  default     = "us-east-1"
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, staging, prod)."
  default     = "dev"
}

variable "project_name" {
  type        = string
  description = "Project name used for resource naming conventions."
  default     = "alerts"
}

variable "owner_email" {
  type        = string
  description = "Owner email address used for cost allocation tagging."
  default     = "devops-team@example.com"
}

variable "subscriber_email" {
  type        = string
  description = "The email address to subscribe to the SNS topic."

  validation {
    condition     = can(regex("^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}$", var.subscriber_email))
    error_message = "The subscriber_email value must be a valid email address."
  }
}

# ==============================================================================
# Local Variables
# ==============================================================================

locals {
  # Consistent naming scheme used across resources
  name_prefix = "${var.project_name}-${var.environment}"
}

# ==============================================================================
# Resources
# ==============================================================================

# SNS Topic
resource "aws_sns_topic" "alerts" {
  name = "${local.name_prefix}-topic"

  # Resource-specific tags merged with provider default tags
  tags = {
    Name  = "${local.name_prefix}-topic"
    Owner = var.owner_email
  }
}

# SNS Email Subscription
resource "aws_sns_topic_subscription" "email_subscription" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.subscriber_email
}

# ==============================================================================
# Outputs
# ==============================================================================

output "sns_topic_arn" {
  description = "The Amazon Resource Name (ARN) of the created SNS topic."
  value       = aws_sns_topic.alerts.arn
}

output "sns_topic_name" {
  description = "The name of the created SNS topic."
  value       = aws_sns_topic.alerts.name
}
```

---

### Key Practices Included

1. **Provider Pinning**: The `aws` provider version is restricted (`~> 5.0`) inside the `terraform` block to prevent breaking changes on future updates.
2. **Consistent Naming**: Uses local variable `local.name_prefix` combined from project name and environment (`alerts-dev-topic`) to ensure standard resource naming.
3. **Structured Tagging**: Uses AWS provider `default_tags` for standard attributes (`Environment`, `Project`, `ManagedBy`) and explicit resource tags (`Owner`, `Name`) for cost allocation tracking.
4. **Input Validation**: The `subscriber_email` variable uses a regex validation block to catch malformed email strings prior to calling AWS APIs.
5. **Topic Output**: Exposes `sns_topic_arn` as a descriptive output for modular reuse.

> **Note on Email Subscriptions in AWS**: When deployed, AWS will set the subscription to a `PendingConfirmation` state. AWS automatically emails a confirmation link to the provided address (`var.subscriber_email`). The subscriber must click that link to start receiving notifications.