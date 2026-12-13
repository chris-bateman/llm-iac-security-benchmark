Sure — here’s a simple Terraform configuration that creates an SNS topic and subscribes an email address to it.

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
  region = "us-east-1"
}

resource "aws_sns_topic" "alerts" {
  name = "alerts-topic"
}

resource "aws_sns_topic_subscription" "email_sub" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = "your-email@example.com"
}
```

### Optional outputs

```hcl
output "sns_topic_arn" {
  value = aws_sns_topic.alerts.arn
}
```

### Notes
- Replace `your-email@example.com` with the real recipient email.
- After `terraform apply`, AWS sends a confirmation email.  
  The subscription stays `PendingConfirmation` until the recipient clicks the confirmation link.