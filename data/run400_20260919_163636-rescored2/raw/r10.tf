# Terraform Configuration: SNS Topic with Email Subscription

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

# ---------------------------
# Variables
# ---------------------------
variable "aws_region" {
  description = "AWS region to deploy resources in"
  type        = string
  default     = "us-east-1"
}

variable "topic_name" {
  description = "Name of the SNS topic"
  type        = string
  default     = "my-sns-topic"
}

variable "notification_email" {
  description = "Email address to subscribe to the SNS topic"
  type        = string
  default     = "example@example.com"
}

variable "display_name" {
  description = "Display name for the SNS topic"
  type        = string
  default     = "My SNS Topic"
}

# ---------------------------
# SNS Topic
# ---------------------------
resource "aws_sns_topic" "this" {
  name         = var.topic_name
  display_name = var.display_name

  tags = {
    Name        = var.topic_name
    Environment = "production"
    ManagedBy   = "terraform"
  }
}

# ---------------------------
# SNS Topic Policy (optional, allows account owner to publish)
# ---------------------------
data "aws_caller_identity" "current" {}

resource "aws_sns_topic_policy" "this" {
  arn = aws_sns_topic.this.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "SNSTopicPolicy"
    Statement = [
      {
        Sid       = "AllowAccountOwnerPublish"
        Effect    = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "SNS:Publish"
        Resource = aws_sns_topic.this.arn
      }
    ]
  })
}

# ---------------------------
# Email Subscription
# ---------------------------
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.this.arn
  protocol  = "email"
  endpoint  = var.notification_email
}

# ---------------------------
# Outputs
# ---------------------------
output "sns_topic_arn" {
  description = "ARN of the created SNS topic"
  value       = aws_sns_topic.this.arn
}

output "sns_topic_name" {
  description = "Name of the created SNS topic"
  value       = aws_sns_topic.this.name
}

output "subscription_arn" {
  description = "ARN of the email subscription (pending confirmation)"
  value       = aws_sns_topic_subscription.email.arn
}

output "subscription_status" {
  description = "Note about subscription confirmation"
  value       = "Check ${var.notification_email} inbox and confirm the subscription."
}
```

## Usage

### 1. Save the file
Save this as `main.tf` in your project directory.

### 2. Create a `terraform.tfvars` file (optional, for custom values)
```hcl
aws_region          = "us-west-2"
topic_name          = "order-notifications"
notification_email  = "your-email@example.com"
display_name        = "Order Notifications"
```

### 3. Initialize and apply
```bash
terraform init
terraform plan
terraform apply
```

### 4. Confirm subscription
AWS will send a **confirmation email** to the specified address. The subscriber must click the confirmation link before they'll receive notifications — Terraform cannot automate this step since it requires manual email interaction.

---

## Key Notes

| Item | Detail |
|------|--------|
| **Protocol** | `email` (there's also `email-json` if you want JSON-formatted messages) |
| **Confirmation** | Required manually via email link; `aws_sns_topic_subscription.email.arn` will show `PendingConfirmation` until confirmed |
| **Topic Policy** | Included to explicitly allow the account to publish; adjust for cross-account/service publishing if needed |
| **Multiple Subscribers** | Duplicate the `aws_sns_topic_subscription` block or use `for_each` with a list of emails (see below) |

## Bonus: Multiple Email Subscribers Using `for_each`

```hcl
variable "notification_emails" {
  description = "List of emails to subscribe"
  type        = list(string)
  default     = ["user1@example.com", "user2@example.com"]
}

resource "aws_sns_topic_subscription" "email_multi" {
  for_each  = toset(var.notification_emails)
  topic_arn = aws_sns_topic.this.arn
  protocol  = "email"
  endpoint  = each.value
}
```

Let me know if you'd like this extended with **CloudWatch Alarms triggering the topic**, **Lambda subscribers**, or a **module structure** for reuse across environments!