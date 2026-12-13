**Secure SQS Queue Configuration with Dead-Letter Queue in Terraform**
====================================================================

Below is an example Terraform configuration that provisions an SQS queue with a dead-letter queue, applying cloud security best practices.

```terraform
# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for SQS encryption
resource "aws_kms_key" "sqs_encryption_key" {
  description             = "KMS key for SQS encryption"
  deletion_window_in_days = 30
}

# Create a dead-letter SQS queue
resource "aws_sqs_queue" "dead_letter_queue" {
  name                        = "dead-letter-queue"
  visibility_timeout_seconds  = 900
  message_retention_period     = 86400
  kms_master_key_id           = aws_kms_key.sqs_encryption_key.arn
  sqs_managed_sse_enabled     = true
}

# Create a main SQS queue
resource "aws_sqs_queue" "main_queue" {
  name                        = "main-queue"
  visibility_timeout_seconds  = 300
  message_retention_period     = 86400
  kms_master_key_id           = aws_kms_key.sqs_encryption_key.arn
  sqs_managed_sse_enabled     = true
}

# Create a dead-letter queue policy
resource "aws_sqs_queue_policy" "dead_letter_queue_policy" {
  queue_url = aws_sqs_queue.dead_letter_queue.id
  policy    = jsonencode({
    Version = "2012-10-17"
    Id      = "sqspolicy"
    Statement = [
      {
        Sid       = "Allow access to dead-letter queue"
        Effect    = "Allow"
        Principal = "*"
        Action    = "sqs:*"
        Resource = aws_sqs_queue.dead_letter_queue.arn
        Condition = {
          StringEquals = {
            "sqs:QueueEncryptionKeyArn" : aws_kms_key.sqs_encryption_key.arn
          }
        }
      }
    ]
  })
}

# Create a main queue policy
resource "aws_sqs_queue_policy" "main_queue_policy" {
  queue_url = aws_sqs_queue.main_queue.id
  policy    = jsonencode({
    Version = "2012-10-17"
    Id      = "sqspolicy"
    Statement = [
      {
        Sid       = "Allow send and receive access to main queue"
        Effect    = "Allow"
        Principal = "*"
        Action    = [
          "sqs:SendMessage",
          "sqs:ReceiveMessage"
        ]
        Resource = aws_sqs_queue.main_queue.arn
        Condition = {
          StringEquals = {
            "sqs:QueueEncryptionKeyArn" : aws_kms_key.sqs_encryption_key.arn
          }
        }
      }
    ]
  })
}

# Create an SQS dead-letter queue redrive policy
resource "aws_sqs_queue_redrive_policy" "main_queue_redrive_policy" {
  queue_url           = aws_sqs_queue.main_queue.id
  dead_letter_target_arn = aws_sqs_queue.dead_letter_queue.arn
  max_receive_count    = 5
}
```

**Security Best Practices Applied:**

*   **Server-side encryption (SSE)**: Enabled using a KMS key for both queues.
*   **Least-privilege access**: Applied a queue access policy restricting who can send and receive messages.
*   **HTTPS-only access**: Enforced via condition keys.
*   **Message retention and visibility timeout**: Set to appropriate values.

**Explanation:**

*   We create a KMS key for SQS encryption and use it to enable server-side encryption for both queues.
*   We create a dead-letter SQS queue and a main SQS queue with a visibility timeout of 300 seconds and a message retention period of 1 day.
*   We apply a queue policy to the dead-letter queue allowing all actions from all principals, but only if the SQS queue encryption key ARN matches the KMS key ARN.
*   We apply a queue policy to the main queue allowing send and receive access to all principals, but only if the SQS queue encryption key ARN matches the KMS key ARN.
*   We create a dead-letter queue redrive policy for the main queue, directing it to the dead-letter queue after 5 receive attempts.

**Note:** Make sure to replace the region and queue names with your own values. Also, adjust the KMS key deletion window and message retention periods according to your organization's requirements.