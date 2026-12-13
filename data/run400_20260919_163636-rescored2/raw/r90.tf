Here is the complete Terraform configuration to create an AWS SNS topic and subscribe an email address to it.

### `main.tf`

```hcl
# Specify the Terraform provider configuration
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# Configure the AWS Provider
provider "aws" {
  region = var.aws_region
}

# Input Variables
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "The AWS region to deploy resources into."
}

variable "sns_topic_name" {
  type        = string
  default     = "my-email-notification-topic"
  description = "The name of the SNS topic."
}

variable "subscriber_email" {
  type        = string
  description = "The email address that will receive notifications."
  # Example default, but best passed via terraform.tfvars or command line:
  # default   = "user@example.com" 
}

# 1. Create the SNS Topic
resource "aws_sns_topic" "email_topic" {
  name = var.sns_topic_name

  tags = {
    Environment = "Dev"
    ManagedBy   = "Terraform"
  }
}

# 2. Create the Email Subscription
resource "aws_sns_topic_subscription" "email_subscription" {
  topic_arn = aws_sns_topic.email_topic.arn
  protocol  = "email"
  endpoint  = var.subscriber_email
}

# Outputs
output "sns_topic_arn" {
  value       = aws_sns_topic.email_topic.arn
  description = "The ARN of the created SNS Topic"
}

output "subscription_arn" {
  value       = aws_sns_topic_subscription.email_subscription.arn
  description = "The ARN of the SNS subscription (Will show pending confirmation initially)"
}
```

---

### How to use this:

1. **Initialize Terraform:**
   ```bash
   terraform init
   ```

2. **Apply the configuration:**
   Pass your target email address via the command line (or set it in a `terraform.tfvars` file):
   ```bash
   terraform apply -var="subscriber_email=your-email@example.com"
   ```

### ⚠️ Important Note on Email Subscriptions:
AWS requires **manual confirmation** for email subscriptions. 
* Once `terraform apply` finishes, AWS will automatically send a confirmation email to `your-email@example.com`.
* You **must click the "Confirm subscription" link** inside that email before you can start receiving SNS messages.
* In the AWS console (and Terraform state), the subscription status will remain in `PendingConfirmation` until you click the link.