Here is a complete, production-ready Terraform configuration that provisions an AWS SQS queue with a Dead-Letter Queue (DLQ), following infrastructure-as-code best practices.

---

### `versions.tf`
Pins the Terraform required version and the AWS provider version.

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
```

---

### `variables.tf`
Defines configurable inputs, including the required `max_receive_count` with validation, ownership tags, and queue naming.

```hcl
variable "aws_region" {
  type        = string
  description = "The AWS region where resources will be provisioned."
  default     = "us-east-1"
}

variable "environment" {
  type        = string
  description = "Target deployment environment (e.g., dev, staging, prod)."
  default     = "prod"
}

variable "queue_name" {
  type        = string
  description = "Base name for the SQS queue."
  default     = "orders-processing"
}

variable "max_receive_count" {
  type        = number
  description = "The maximum number of times a message can be received before being sent to the dead-letter queue."
  default     = 5

  validation {
    condition     = var.max_receive_count >= 1 && var.max_receive_count <= 1000
    error_message = "The max_receive_count value must be between 1 and 1000."
  }
}

variable "owner" {
  type        = string
  description = "Team or individual responsible for maintaining these resources (used for cost tracking)."
  default     = "backend-platform-team"
}

variable "project" {
  type        = string
  description = "Project name associated with these resources (used for cost allocation)."
  default     = "order-fulfillment"
}
```

---

### `main.tf`
Defines local variables, the provider block, the main queue, and the dead-letter queue.

```hcl
provider "aws" {
  region = var.aws_region
}

locals {
  # Consistent naming conventions
  main_queue_name = "${var.environment}-${var.queue_name}"
  dlq_queue_name  = "${var.environment}-${var.queue_name}-dlq"

  # Cost allocation & ownership tags applied globally to resources
  common_tags = {
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    ManagedBy   = "Terraform"
  }
}

# 1. Dead-Letter Queue (DLQ)
# Provisioned first so its ARN can be referenced by the main queue.
resource "aws_sqs_queue" "dlq" {
  name                      = local.dlq_queue_name
  message_retention_seconds = 1209600 # 14 days (maximum retention for investigation)
  sqs_managed_sse_enabled   = true    # Server-side encryption enabled by default

  tags = merge(
    local.common_tags,
    {
      Name      = local.dlq_queue_name
      QueueType = "DeadLetterQueue"
    }
  )
}

# 2. Main SQS Queue
resource "aws_sqs_queue" "main" {
  name                      = local.main_queue_name
  message_retention_seconds = 345600 # 4 days
  sqs_managed_sse_enabled   = true

  # Configures the redrive policy to route unprocessable messages to the DLQ
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })

  tags = merge(
    local.common_tags,
    {
      Name      = local.main_queue_name
      QueueType = "MainQueue"
    }
  )
}
```

---

### `outputs.tf`
Exposes queue URLs and ARNs for consumption by downstream systems or Terraform configurations.

```hcl
output "main_queue_url" {
  description = "The URL of the primary SQS queue."
  value       = aws_sqs_queue.main.url
}

output "main_queue_arn" {
  description = "The ARN of the primary SQS queue."
  value       = aws_sqs_queue.main.arn
}

output "dlq_url" {
  description = "The URL of the Dead-Letter Queue (DLQ)."
  value       = aws_sqs_queue.dlq.url
}

output "dlq_arn" {
  description = "The ARN of the Dead-Letter Queue (DLQ)."
  value       = aws_sqs_queue.dlq.arn
}
```

---

### Best Practices Applied

1. **Explicit Version Pinning**: `required_providers` pins the AWS provider to `~> 5.0` to avoid breaking changes when major versions are released.
2. **Naming Consistency**: Standardized names (`${environment}-${queue_name}` and `${environment}-${queue_name}-dlq`) ensure predictable environment isolation and resource tracking.
3. **Cost & Metadata Tagging**: Standardized tags (`Environment`, `Owner`, `Project`, `ManagedBy`) allow precise cost breakdown using AWS Cost Explorer and simplified governance.
4. **Input Validation**: The `max_receive_count` variable includes a `validation` block to catch invalid parameter inputs before execution.
5. **DLQ Retention Strategy**: The DLQ retention period is set to 14 days (`1209600` seconds) to give engineers ample time to inspect and replay poisoned messages before expiration.
6. **Security Default**: Explicitly enables `sqs_managed_sse_enabled = true` for automated server-side encryption at rest.