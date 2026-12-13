**SQS Queue with Dead-Letter Queue Terraform Configuration**
===========================================================

Below is a Terraform configuration that provisions an SQS queue with a dead-letter queue, following general infrastructure best practices.

```terraform
# File: main.tf

# Pin the AWS provider version
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 4.0.0"
    }
  }
}

# Configure the AWS provider
provider "aws" {
  region = "us-west-2"
}

# Input variable for maximum receive count
variable "max_receive_count" {
  type        = number
  description = "The maximum number of times a message can be received before being sent to the dead-letter queue"
}

# Create SQS dead-letter queue
resource "aws_sqs_queue" "dead_letter_queue" {
  name                        = "my-dead-letter-queue"
  delay_seconds               = 0
  visibility_timeout_seconds  = 0
  message_retention_period     = 86400 // 1 day
  receive_wait_time_seconds    = 20

  tags = {
    Environment = "dev"
    Owner       = "infra-team"
    Purpose     = "dead-letter-queue"
  }
}

# Create SQS queue with dead-letter queue
resource "aws_sqs_queue" "main_queue" {
  name                        = "my-main-queue"
  delay_seconds               = 0
  visibility_timeout_seconds  = 30
  message_retention_period     = 86400 // 1 day
  receive_wait_time_seconds    = 20

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dead_letter_queue.arn
    maxReceiveCount     = var.max_receive_count
  })

  tags = {
    Environment = "dev"
    Owner       = "infra-team"
    Purpose     = "main-queue"
  }
}

# Output SQS queue URLs
output "main_queue_url" {
  value       = aws_sqs_queue.main_queue.id
  description = "The URL of the main SQS queue"
}

output "dead_letter_queue_url" {
  value       = aws_sqs_queue.dead_letter_queue.id
  description = "The URL of the dead-letter SQS queue"
}
```

**Example Usage**
---------------

To use this configuration, create a `terraform.tfvars` file with the following content:

```terraform
# File: terraform.tfvars

max_receive_count = 5
```

Then, run the following commands:

```bash
terraform init
terraform apply
```

This will provision an SQS queue with a dead-letter queue, using the specified `max_receive_count`. The URLs of both queues will be outputted.

**Notes**
-----

*   This configuration assumes you have an AWS account and the necessary credentials configured.
*   The `max_receive_count` variable controls the number of times a message can be received before being sent to the dead-letter queue.
*   The dead-letter queue and main queue have consistent naming conventions and descriptive tags for cost allocation and ownership.
*   The `redrive_policy` attribute is used to configure the dead-letter queue for the main queue.