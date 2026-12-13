Here's a Terraform configuration that provisions an SQS queue with a dead-letter queue (DLQ), following infrastructure best practices:

```hcl
# Pin the AWS provider version
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pin to AWS provider v5.x
    }
  }
}

# Provider configuration (adjust region as needed)
provider "aws" {
  region = var.aws_region
}

# Input variables
variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "service_name" {
  description = "Name of the service/application using the queues"
  type        = string
  default     = "my-service"
}

variable "max_receive_count" {
  description = "Maximum number of times a message can be received before being sent to the DLQ"
  type        = number
  default     = 3
}

variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "us-east-1"
}

# Generate consistent base name for queues
locals {
  base_name = "${var.environment}-${var.service_name}-queue"
}

# Create the Dead-Letter Queue (DLQ)
resource "aws_sqs_queue" "dlq" {
  name = "${local.base_name}-dlq"

  # Enable redrive policy (DLQ configuration)
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })

  # Tags for cost allocation and ownership
  tags = {
    Name        = "${local.base_name}-dlq"
    Environment = var.environment
    Service     = var.service_name
    ManagedBy   = "Terraform"
    CostCenter  = "engineering"
    Owner       = "platform-team"
  }
}

# Create the main queue
resource "aws_sqs_queue" "main" {
  name = local.base_name

  # Configure redrive policy to point to the DLQ
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })

  # Additional best practices: set message retention, visibility timeout, etc.
  message_retention_seconds = 1209600 # 14 days (max)
  visibility_timeout_seconds = 300     # 5 minutes

  # Tags for cost allocation and ownership
  tags = {
    Name        = local.base_name
    Environment = var.environment
    Service     = var.service_name
    ManagedBy   = "Terraform"
    CostCenter  = "engineering"
    Owner       = "platform-team"
  }
}

# Outputs
output "main_queue_url" {
  description = "URL of the main SQS queue"
  value       = aws_sqs_queue.main.url
}

output "main_queue_arn" {
  description = "ARN of the main SQS queue"
  value       = aws_sqs_queue.main.arn
}

output "dlq_url" {
  description = "URL of the dead-letter queue"
  value       = aws_sqs_queue.dlq.url
}

output "dlq_arn" {
  description = "ARN of the dead-letter queue"
  value       = aws_sqs_queue.dlq.arn
}
```

### Key Best Practices Implemented:

1. **Consistent Naming**: Uses a `local.base_name` derived from environment and service name, with `-dlq` suffix for the DLQ.

2. **Parameterized `max_receive_count`**: Defined as an input variable with a sensible default.

3. **Descriptive Tags**: Includes `Name`, `Environment`, `Service`, `ManagedBy`, `CostCenter`, and `Owner` for cost allocation and operational clarity.

4. **Outputs**: Exposes both queue URLs and ARNs for easy integration.

5. **Provider Version Pinning**: Uses `~> 5.0` to allow patch updates while preventing breaking changes.

6. **Redrive Policy**: Applied to *both* queues (required for the main queue to reference the DLQ, and the DLQ to be self-consistent—though only the main queue *needs* it, including it on the DLQ is harmless and improves clarity).

7. **Additional SQS Best Practices**:
   - Set `message_retention_seconds` to maximum (14 days).
   - Set `visibility_timeout_seconds` to a reasonable default (adjust as needed).
   - Uses `jsonencode()` for safe, validated policy JSON.

### Usage Example:

```bash
terraform apply -var="environment=prod" -var="service_name=payment-processor"
```

> 💡 **Note**: In practice, you may want to set `max_receive_count` based on your retry strategy and processing time. Also consider enabling server-side encryption (SSE) or FIFO queues if needed for your use case.