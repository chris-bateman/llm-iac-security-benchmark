Here’s a simple Terraform configuration that creates:

- a primary SQS queue
- a dead-letter queue (DLQ)
- a redrive policy so failed messages move to the DLQ after a set number of receives

```hcl
terraform {
  required_version = ">= 1.5.0"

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

# Dead-letter queue
resource "aws_sqs_queue" "dlq" {
  name                      = "my-app-dlq"
  message_retention_seconds = 1209600 # 14 days
}

# Main queue
resource "aws_sqs_queue" "main" {
  name                       = "my-app-queue"
  visibility_timeout_seconds = 30
  message_retention_seconds  = 345600 # 4 days

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 5
  })
}

output "main_queue_url" {
  value = aws_sqs_queue.main.url
}

output "dlq_url" {
  value = aws_sqs_queue.dlq.url
}
```

If you want, I can also provide a version with variables (`queue_name`, `max_receive_count`, `region`) to make it reusable across environments.