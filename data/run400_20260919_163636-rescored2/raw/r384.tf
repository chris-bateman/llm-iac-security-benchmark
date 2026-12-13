Here's a Terraform configuration that follows infrastructure best practices for creating an SNS topic with an email subscription:

```hcl
# Pin the AWS provider to a specific version for stability
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pin to latest 5.x version; adjust as needed
    }
  }
}

# Configure the AWS provider
provider "aws" {
  region = var.aws_region
}

# Input variable for email subscription
variable "subscription_email" {
  description = "Email address to subscribe to the SNS topic"
  type        = string
  validation {
    condition     = can(regex("^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}$", var.subscription_email))
    error_message = "The subscription_email must be a valid email address."
  }
}

# Input variable for AWS region (defaults to us-east-1)
variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "us-east-1"
}

# SNS topic with consistent naming and tagging
resource "aws_sns_topic" "application_notifications" {
  name = "application-notifications"

  # Tags for cost allocation and ownership
  tags = {
    Name        = "application-notifications-topic"
    Environment = var.environment
    Owner       = var.owner
    Service     = "sns"
    CostCenter  = var.cost_center
  }
}

# Email subscription for the SNS topic
resource "aws_sns_topic_subscription" "email_notifications" {
  topic_arn = aws_sns_topic.application_notifications.arn
  protocol  = "email"
  endpoint  = var.subscription_email

  # Optional: Add tags to subscription for consistency (though AWS doesn't support tagging subscriptions)
  # Note: AWS SNS subscriptions don't support tags, so we rely on naming consistency and topic tags
}

# Output the SNS topic ARN
output "sns_topic_arn" {
  description = "ARN of the SNS topic"
  value       = aws_sns_topic.application_notifications.arn
}

# Optional: Input variables for environment/ownership tags
variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "owner" {
  description = "Team or individual responsible for the resource"
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center or project code for billing"
  type        = string
  default     = "engineering"
}
```

### Key Best Practices Implemented:

1. **Provider Version Pinning**: Uses `~> 5.0` to allow patch updates while preventing breaking changes.
2. **Consistent Naming**: Resource named `application_notifications` for both topic and subscription (subscription inherits naming via topic reference).
3. **Configurable Input Variable**: `subscription_email` with validation for email format.
4. **Descriptive Tags**: Tags include `Name`, `Environment`, `Owner`, `Service`, and `CostCenter` for cost allocation and ownership.
5. **Output Exposure**: `sns_topic_arn` outputs the topic ARN for use in other modules or documentation.
6. **Modular Design**: Separate variables for environment, owner, and cost center for flexibility.
7. **Validation**: Email format validation prevents invalid subscriptions.

### Usage Example:

```bash
# In a .tfvars file or via -var flags
subscription_email = "user@example.com"
environment        = "prod"
owner              = "platform-team"
cost_center        = "cloud-ops-2024"
```

### Important Notes:

- **Email Confirmation**: After applying, AWS will send a confirmation email to the subscriber. The subscription is only active after confirmation.
- **Tagging Limitation**: AWS SNS subscriptions don't support tags, so tagging is applied only to the topic.
- **Security**: For production, consider using `https` or `sqs` protocol instead of email for better security and automation.

Let me know if you'd like to add features like KMS encryption for the topic, dead-letter queues, or cross-region support!