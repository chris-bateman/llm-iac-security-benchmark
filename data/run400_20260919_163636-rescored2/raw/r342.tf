Here's a complete Terraform configuration that provisions an Amazon SQS queue with a dead-letter queue (DLQ). This setup includes:

- A main SQS queue (`main-queue`)
- A dead-letter queue (`main-queue-dlq`)
- A redrive policy on the main queue to send messages to the DLQ after a specified number of receives

```hcl
# Provider configuration (adjust region as needed)
provider "aws" {
  region = "us-east-1"
}

# Dead-letter queue (DLQ)
resource "aws_sqs_queue" "dlq" {
  name = "main-queue-dlq"

  # Optional: Enable server-side encryption
  # kms_master_key_id = "alias/aws/sqs" # or your custom KMS key

  # Optional: Set retention period (default is 4 days, max 14 days)
  message_retention_seconds = 1209600 # 14 days

  # Optional: Tags
  tags = {
    Name        = "Main Queue DLQ"
    Environment = "production"
  }
}

# Main SQS queue
resource "aws_sqs_queue" "main" {
  name = "main-queue"

  # Redrive policy: defines the DLQ and max receive count
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 3  # After 3 failed receives, move to DLQ
  })

  # Optional: Other queue attributes
  visibility_timeout_seconds = 300        # 5 minutes
  message_retention_seconds  = 1209600    # 14 days (max)
  delay_seconds              = 0          # No delay by default
  receive_wait_time_seconds  = 20         # Enable long polling

  # Optional: Enable server-side encryption
  # kms_master_key_id = "alias/aws/sqs"

  # Tags
  tags = {
    Name        = "Main SQS Queue"
    Environment = "production"
  }
}

# Output the queue URLs and ARNs for reference
output "main_queue_url" {
  value       = aws_sqs_queue.main.url
  description = "URL of the main SQS queue"
}

output "main_queue_arn" {
  value       = aws_sqs_queue.main.arn
  description = "ARN of the main SQS queue"
}

output "dlq_url" {
  value       = aws_sqs_queue.dlq.url
  description = "URL of the dead-letter queue"
}

output "dlq_arn" {
  value       = aws_sqs_queue.dlq.arn
  description = "ARN of the dead-letter queue"
}
```

### Key Points:

- **`redrive_policy`**: This is the critical part. It tells the main queue to move messages to the DLQ after `maxReceiveCount` failed deliveries (i.e., after the message has been received and not deleted `maxReceiveCount` times).
- **`maxReceiveCount`**: Typically set between 3–5. Lower values cause faster DLQ movement; higher values allow more retries.
- **DLQ is just another SQS queue** — you can process it separately for debugging or manual reprocessing.
- **Permissions**: By default, the main queue has permission to send messages to the DLQ (same account, same region). If the DLQ is in a different account or uses KMS encryption, you may need to add a queue policy to grant `sqs:SendMessage` permission.
- **Encryption**: Uncomment and customize `kms_master_key_id` if you need encryption (recommended for production).

### To deploy:
```bash
terraform init
terraform apply
```

Let me know if you'd like to add:
- Cross-account DLQ configuration
- KMS key creation and usage
- Event source mapping (e.g., Lambda consuming the main queue)
- FIFO queue support (requires `fifo_queue = true` and `content_based_deduplication`)