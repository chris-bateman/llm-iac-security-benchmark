# Terraform Configuration: SNS Topic with Email Subscription

## File Structure
```
.
├── versions.tf
├── variables.tf
├── main.tf
└── outputs.tf
```

---

## `versions.tf`
Pins the AWS provider version for reproducible deployments.

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"  # Pinned to major version 5.x
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

## `variables.tf`
Configurable inputs, including the subscription email address.

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Name of the project, used as a prefix for resource naming"
  type        = string
  default     = "notification-service"
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "notification_email" {
  description = "Email address to subscribe to the SNS topic for notifications"
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.notification_email))
    error_message = "The notification_email value must be a valid email address."
  }
}

variable "owner" {
  description = "Owner or team responsible for this resource (for tagging/cost allocation)"
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center identifier for billing allocation"
  type        = string
  default     = "cc-1234"
}
```

---

## `main.tf`
Defines the SNS topic and email subscription with consistent naming and tagging.

```hcl
locals {
  # Consistent naming convention applied across all resources
  resource_name = "${var.project_name}-${var.environment}"

  # Common tags applied to all taggable resources for cost allocation and ownership
  common_tags = {
    Name        = local.resource_name
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "terraform"
  }
}

resource "aws_sns_topic" "this" {
  name = "${local.resource_name}-topic"

  tags = local.common_tags
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.this.arn
  protocol  = "email"
  endpoint  = var.notification_email

  # Note: SNS email subscriptions require manual confirmation via email link.
  # Terraform cannot auto-confirm this; the subscriber must click the link sent by AWS.
}
```

---

## `outputs.tf`
Exposes the SNS topic ARN for downstream use (e.g., other modules, CloudWatch alarms, IAM policies).

```hcl
output "sns_topic_arn" {
  description = "ARN of the created SNS topic"
  value       = aws_sns_topic.this.arn
}

output "sns_topic_name" {
  description = "Name of the created SNS topic"
  value       = aws_sns_topic.this.name
}

output "subscription_arn" {
  description = "ARN of the email subscription (will be 'PendingConfirmation' until the recipient confirms via email)"
  value       = aws_sns_topic_subscription.email.arn
}
```

---

## Example `terraform.tfvars`
```hcl
aws_region          = "us-east-1"
project_name        = "order-alerts"
environment         = "prod"
notification_email  = "devops-team@example.com"
owner               = "devops-team"
cost_center         = "cc-5678"
```

---

## Key Best Practices Applied

| Practice | Implementation |
|---|---|
| **Consistent naming** | `local.resource_name` (`${project_name}-${environment}`) is reused as the base for both the topic (`-topic` suffix) and referenced implicitly by the subscription via `topic_arn` |
| **Descriptive tagging** | `local.common_tags` includes `Project`, `Environment`, `Owner`, `CostCenter`, and `ManagedBy` — standard fields for cost allocation and accountability |
| **Configurable email** | `notification_email` variable with **input validation** (regex) to catch malformed addresses early |
| **Output ARN** | `sns_topic_arn` output exposed for use in IAM policies, CloudWatch alarms, or other modules |
| **Pinned provider version** | `~> 5.0` constraint in `required_providers` prevents unexpected breaking changes from major version bumps |
| **Separation of concerns** | Split into `versions.tf`, `variables.tf`, `main.tf`, `outputs.tf` for readability and maintainability |

### ⚠️ Important Note
SNS email subscriptions require **manual confirmation**. After `terraform apply`, the subscriber must click the confirmation link sent to their inbox — Terraform cannot automate this step, and the subscription will show `PendingConfirmation` status until then.