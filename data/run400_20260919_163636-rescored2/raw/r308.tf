Here’s a clean Terraform setup that creates:

- a **primary SQS queue**
- a **dead-letter queue (DLQ)**
- **consistent naming**
- **descriptive tags**
- **parameterized `max_receive_count`**
- **outputs for both queue URLs**
- **pinned AWS provider version**

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60" # pinned to 5.x, tested around 5.60+
    }
  }
}
```

### `provider.tf`
```hcl
provider "aws" {
  region = var.aws_region
}
```

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region for resources."
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix used for consistent queue naming."
  type        = string
}

variable "max_receive_count" {
  description = "How many times a message can be received before moving to DLQ."
  type        = number
  default     = 5
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)."
  type        = string
}

variable "owner" {
  description = "Team or owner responsible for this infrastructure."
  type        = string
}

variable "cost_center" {
  description = "Cost center or billing code for allocation."
  type        = string
}

variable "additional_tags" {
  description = "Optional extra tags to merge with standard tags."
  type        = map(string)
  default     = {}
}
```

### `main.tf`
```hcl
locals {
  primary_queue_name = "${var.name_prefix}-queue"
  dlq_queue_name     = "${var.name_prefix}-queue-dlq"

  common_tags = merge(
    {
      Name        = var.name_prefix
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
      Service     = "SQS"
    },
    var.additional_tags
  )
}

resource "aws_sqs_queue" "dlq" {
  name = local.dlq_queue_name

  tags = merge(
    local.common_tags,
    {
      QueueRole = "dead-letter"
      Name      = local.dlq_queue_name
    }
  )
}

resource "aws_sqs_queue" "primary" {
  name = local.primary_queue_name

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })

  tags = merge(
    local.common_tags,
    {
      QueueRole = "primary"
      Name      = local.primary_queue_name
    }
  )
}
```

### `outputs.tf`
```hcl
output "primary_queue_url" {
  description = "URL of the primary SQS queue."
  value       = aws_sqs_queue.primary.url
}

output "dlq_queue_url" {
  description = "URL of the dead-letter SQS queue."
  value       = aws_sqs_queue.dlq.url
}
```

---

If you want, I can also provide:
1. a `terraform.tfvars` example, and  
2. an extended version including encryption (KMS), message retention tuning, and queue access policy best practices.