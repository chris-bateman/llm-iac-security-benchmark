Absolutely—here’s a clean Terraform setup that follows those best practices.

### `main.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # pinned major/minor range
    }
  }
}

provider "aws" {
  region = var.aws_region
}

locals {
  # Consistent naming used by all related resources
  sns_name = "${var.project}-${var.environment}-notifications"

  common_tags = {
    Name        = local.sns_name
    Project     = var.project
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "Terraform"
  }
}

resource "aws_sns_topic" "notifications" {
  name = local.sns_name
  tags = local.common_tags
}

resource "aws_sns_topic_subscription" "notifications_email" {
  topic_arn = aws_sns_topic.notifications.arn
  protocol  = "email"
  endpoint  = var.subscription_email
}
```

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region where resources are created."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project or application name used in resource naming and tagging."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)."
  type        = string
}

variable "owner" {
  description = "Owning team or individual for accountability."
  type        = string
}

variable "cost_center" {
  description = "Cost center identifier for chargeback/showback."
  type        = string
}

variable "subscription_email" {
  description = "Email address to subscribe to SNS topic notifications."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.subscription_email))
    error_message = "subscription_email must be a valid email address."
  }
}
```

### `outputs.tf`
```hcl
output "sns_topic_arn" {
  description = "ARN of the SNS topic."
  value       = aws_sns_topic.notifications.arn
}
```

### Optional example `terraform.tfvars`
```hcl
project            = "billing"
environment        = "prod"
owner              = "platform-team"
cost_center        = "CC-1234"
subscription_email = "alerts@example.com"
aws_region         = "us-east-1"
```

**Note:** For `email` protocol subscriptions, AWS sends a confirmation email that must be accepted before notifications are delivered.