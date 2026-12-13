**Secure SQS Queue Terraform Configuration**
=============================================

Below is a Terraform configuration that creates a secure SQS queue with a dead-letter queue for failed messages, meeting Copperstone's internal security baseline.

```terraform
# File: sqs.tf

# Create a new SQS queue for transaction events
resource "aws_sqs_queue" "transaction_events" {
  name                        = "transaction-events-queue"
  delay_seconds               = 0
  message_retention_period     = 86400 # 1 day
  receive_wait_time_seconds   = 20
  visibility_timeout_seconds  = 300 # 5 minutes
}

# Create a dead-letter queue for failed messages
resource "aws_sqs_queue" "transaction_events_dlq" {
  name                        = "transaction-events-dlq"
  delay_seconds               = 0
  message_retention_period     = 604800 # 7 days
  receive_wait_time_seconds   = 20
  visibility_timeout_seconds  = 300 # 5 minutes
}

# Create a redrive policy for the transaction events queue
resource "aws_sqs_queue_redrive_policy" "transaction_events_policy" {
  queue_url = aws_sqs_queue.transaction_events.id
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.transaction_events_dlq.arn
    maxReceiveCount     = 5
  })
}

# Create an IAM policy for the SQS queues
resource "aws_iam_policy" "sqs_policy" {
  name        = "sqs-policy"
  description = "Policy for SQS queues"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "sqs:SendMessage",
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueAttributes",
        ]
        Resource = [
          aws_sqs_queue.transaction_events.arn,
          aws_sqs_queue.transaction_events_dlq.arn,
        ]
      },
    ]
  })
}

# Create an IAM role for the SQS queues
resource "aws_iam_role" "sqs_role" {
  name        = "sqs-role"
  description = "Role for SQS queues"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "sqs.amazonaws.com"
        }
        Effect = "Allow"
      },
    ]
  })
}

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "sqs_attachment" {
  role       = aws_iam_role.sqs_role.name
  policy_arn = aws_iam_policy.sqs_policy.arn
}

# Output the ARN of the transaction events queue
output "transaction_events_queue_arn" {
  value       = aws_sqs_queue.transaction_events.arn
  description = "The ARN of the transaction events queue"
}

# Output the ARN of the dead-letter queue
output "transaction_events_dlq_arn" {
  value       = aws_sqs_queue.transaction_events_dlq.arn
  description = "The ARN of the dead-letter queue"
}
```

**Security Considerations:**

* The SQS queues are created with a visibility timeout of 5 minutes, which means that a message will be hidden from the queue for 5 minutes after it is received.
* The dead-letter queue is configured to store failed messages for 7 days.
* The IAM policy allows only specific actions on the SQS queues, and only allows access from the SQS service.
* The IAM role is created with a assume role policy that only allows the SQS service to assume the role.

**Example Usage:**

To use this configuration, create a new Terraform module and add the above code to a file named `sqs.tf`. Then, run `terraform init` and `terraform apply` to create the SQS queues and IAM policy.

You can then use the output values to configure your order service and fulfilment service to send and receive messages from the SQS queues.

```terraform
# File: main.tf

module "sqs" {
  source = file("./sqs.tf")
}

# Use the output values to configure your services
resource "aws_lambda_function" "order_service" {
  # ...
  environment {
    variables = {
      TRANSACTION_EVENTS_QUEUE_ARN = module.sqs.transaction_events_queue_arn
    }
  }
}

resource "aws_lambda_function" "fulfilment_service" {
  # ...
  environment {
    variables = {
      TRANSACTION_EVENTS_QUEUE_ARN = module.sqs.transaction_events_queue_arn
    }
  }
}
```