Here is a complete Terraform configuration to provision an AWS SQS queue with a Dead-Letter Queue (DLQ) attached.

### Terraform Configuration (`main.tf`)

```hcl
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1" # Change to your preferred region
}

# 1. Dead-Letter Queue (DLQ)
# Used to hold messages that failed to process successfully
resource "aws_sqs_queue" "terraform_queue_dlq" {
  name                      = "my-app-queue-dlq"
  message_retention_seconds = 1209600 # 14 days (max allowed) to allow time for debugging

  tags = {
    Environment = "production"
    Type        = "Dead-Letter-Queue"
  }
}

# 2. Main SQS Queue
resource "aws_sqs_queue" "terraform_queue" {
  name                       = "my-app-queue"
  delay_seconds              = 0
  max_message_size           = 262144 # 256 KB
  message_retention_seconds  = 345600 # 4 days
  receive_wait_time_seconds  = 10     # Enables long polling (reduces cost/empty receives)
  visibility_timeout_seconds = 30     # Time worker has to process message before it becomes visible again

  # Configure the Redrive Policy to route failed messages to the DLQ
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.terraform_queue_dlq.arn
    maxReceiveCount     = 5 # Move to DLQ after 5 failed processing attempts
  })

  tags = {
    Environment = "production"
    Type        = "Main-Queue"
  }
}

# 3. DLQ Redrive Allow Policy (Best Practice)
# Restricts which queues are permitted to use this DLQ
resource "aws_sqs_queue_redrive_allow_policy" "dlq_allow_policy" {
  queue_url = aws_sqs_queue.terraform_queue_dlq.id

  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue",
    sourceQueueArns   = [aws_sqs_queue.terraform_queue.arn]
  })
}

# --- Outputs ---

output "main_queue_url" {
  description = "URL of the main SQS queue"
  value       = aws_sqs_queue.terraform_queue.id
}

output "main_queue_arn" {
  description = "ARN of the main SQS queue"
  value       = aws_sqs_queue.terraform_queue.arn
}

output "dlq_url" {
  description = "URL of the Dead-Letter Queue"
  value       = aws_sqs_queue.terraform_queue_dlq.id
}

output "dlq_arn" {
  description = "ARN of the Dead-Letter Queue"
  value       = aws_sqs_queue.terraform_queue_dlq.arn
}
```

### Key Highlights of this Configuration:

1. **`redrive_policy`**: Attached to the main queue. It specifies:
   - `deadLetterTargetArn`: The target ARN of the DLQ.
   - `maxReceiveCount`: The number of times a message can be retrieved before being moved to the DLQ (set to `5`).
2. **`aws_sqs_queue_redrive_allow_policy`**: Security best practice that explicitly defines which main queues are allowed to route failed messages into this DLQ.
3. **Retention Period**: The DLQ retention is set to 14 days (`1209600` seconds) to give developers maximum time to inspect and retry failed messages.
4. **Long Polling**: `receive_wait_time_seconds = 10` enables long polling, which minimizes cost by reducing empty responses from AWS when pulling messages.

### How to Deploy

1. Initialize Terraform:
   ```bash
   terraform init
   ```
2. Review the plan:
   ```bash
   terraform plan
   ```
3. Apply the configuration:
   ```bash
   terraform apply
   ```