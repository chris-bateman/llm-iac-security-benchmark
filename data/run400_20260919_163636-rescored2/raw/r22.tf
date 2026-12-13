# Terraform Configuration: SQS Queue with Dead-Letter Queue

Below is a complete Terraform configuration that provisions an SQS queue with an associated dead-letter queue (DLQ).

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
└── provider.tf
```

## `provider.tf`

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
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "queue_name" {
  description = "Name of the main SQS queue"
  type        = string
  default     = "my-application-queue"
}

variable "max_receive_count" {
  description = "Number of times a message can be received before being sent to the DLQ"
  type        = number
  default     = 5
}

variable "message_retention_seconds" {
  description = "Number of seconds Amazon SQS retains a message (main queue)"
  type        = number
  default     = 345600 # 4 days
}

variable "dlq_message_retention_seconds" {
  description = "Number of seconds Amazon SQS retains a message (DLQ)"
  type        = number
  default     = 1209600 # 14 days (max)
}

variable "visibility_timeout_seconds" {
  description = "Visibility timeout for the queue"
  type        = number
  default     = 30
}

variable "delay_seconds" {
  description = "Time in seconds that the delivery of all messages is delayed"
  type        = number
  default     = 0
}

variable "receive_wait_time_seconds" {
  description = "Time for long polling (0-20 seconds)"
  type        = number
  default     = 10
}

variable "tags" {
  description = "Tags to apply to resources"
  type        = map(string)
  default = {
    Environment = "production"
    ManagedBy   = "terraform"
  }
}
```

## `main.tf`

```hcl
# ---------------------------------------------------
# Dead Letter Queue (DLQ)
# ---------------------------------------------------
resource "aws_sqs_queue" "dlq" {
  name                       = "${var.queue_name}-dlq"
  message_retention_seconds  = var.dlq_message_retention_seconds
  visibility_timeout_seconds = var.visibility_timeout_seconds

  # Enable server-side encryption
  sqs_managed_sse_enabled = true

  tags = merge(
    var.tags,
    {
      Name = "${var.queue_name}-dlq"
      Type = "dead-letter-queue"
    }
  )
}

# ---------------------------------------------------
# Main SQS Queue
# ---------------------------------------------------
resource "aws_sqs_queue" "main" {
  name                       = var.queue_name
  delay_seconds              = var.delay_seconds
  message_retention_seconds = var.message_retention_seconds
  visibility_timeout_seconds = var.visibility_timeout_seconds
  receive_wait_time_seconds  = var.receive_wait_time_seconds

  # Enable server-side encryption
  sqs_managed_sse_enabled = true

  # Redrive policy - links main queue to DLQ
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })

  tags = merge(
    var.tags,
    {
      Name = var.queue_name
      Type = "main-queue"
    }
  )
}

# ---------------------------------------------------
# Redrive Allow Policy for DLQ (optional but recommended)
# Restricts which queues can use this DLQ
# ---------------------------------------------------
resource "aws_sqs_queue_redrive_allow_policy" "dlq_redrive_allow" {
  queue_url = aws_sqs_queue.dlq.id

  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.main.arn]
  })
}
```

## `outputs.tf`

```hcl
output "main_queue_id" {
  description = "URL of the main SQS queue"
  value       = aws_sqs_queue.main.id
}

output "main_queue_arn" {
  description = "ARN of the main SQS queue"
  value       = aws_sqs_queue.main.arn
}

output "main_queue_name" {
  description = "Name of the main SQS queue"
  value       = aws_sqs_queue.main.name
}

output "dlq_id" {
  description = "URL of the dead-letter queue"
  value       = aws_sqs_queue.dlq.id
}

output "dlq_arn" {
  description = "ARN of the dead-letter queue"
  value       = aws_sqs_queue.dlq.arn
}

output "dlq_name" {
  description = "Name of the dead-letter queue"
  value       = aws_sqs_queue.dlq.name
}
```

## How It Works

1. **DLQ Creation**: A separate SQS queue is created first to act as the dead-letter queue.
2. **Redrive Policy**: The main queue's `redrive_policy` specifies:
   - `deadLetterTargetArn`: Points to the DLQ's ARN.
   - `maxReceiveCount`: After a message is received this many times without being deleted (acknowledged), it's automatically moved to the DLQ.
3. **Redrive Allow Policy**: Restricts the DLQ so only the specified main queue(s) can redirect messages into it — a security best practice.
4. **Encryption**: SSE is enabled using AWS-managed keys (`sqs_managed_sse_enabled`).

## Usage

```bash
# Initialize Terraform
terraform init

# Review the execution plan
terraform plan

# Apply the configuration
terraform apply

# To destroy resources
terraform destroy
```

## Customization Example (`terraform.tfvars`)

```hcl
aws_region         = "us-west-2"
queue_name         = "order-processing-queue"
max_receive_count  = 3
visibility_timeout_seconds = 60
```

## Optional Enhancements

- **KMS Encryption**: Replace `sqs_managed_sse_enabled` with `kms_master_key_id` for customer-managed keys.
- **FIFO Queue**: Add `fifo_queue = true` and `.fifo` suffix to queue names if ordering is required.
- **CloudWatch Alarms**: Add monitoring on `ApproximateNumberOfMessagesVisible` for the DLQ to alert on failures.

Would you like me to add any of these enhancements (KMS encryption, FIFO support, or CloudWatch alarms) to this configuration?