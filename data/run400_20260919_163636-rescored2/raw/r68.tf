# Terraform SQS Configuration with Dead-Letter Queue

Below is a complete, production-ready Terraform configuration for an SQS queue with an associated dead-letter queue (DLQ), following infrastructure best practices.

## File Structure

```
.
├── versions.tf
├── variables.tf
├── main.tf
└── outputs.tf
```

---

### `versions.tf`

Pins the AWS provider to a specific major version range for reproducibility.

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
  region = var.aws_region
}
```

---

### `variables.tf`

All configurable parameters, including the maximum receive count, are exposed as inputs with sensible defaults and validation.

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Name of the project, used as a prefix for resource naming."
  type        = string
  default     = "myapp"
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "queue_name" {
  description = "Base name for the SQS queue (DLQ suffix is appended automatically for the dead-letter queue)."
  type        = string
  default     = "primary-queue"
}

variable "max_receive_count" {
  description = "Number of times a message can be received before being moved to the dead-letter queue."
  type        = number
  default     = 5

  validation {
    condition     = var.max_receive_count >= 1 && var.max_receive_count <= 1000
    error_message = "max_receive_count must be between 1 and 1000 (SQS redrive policy limits)."
  }
}

variable "message_retention_seconds" {
  description = "Number of seconds SQS retains a message (main queue). DLQ retains messages for the max allowed period."
  type        = number
  default     = 345600 # 4 days
}

variable "dlq_message_retention_seconds" {
  description = "Number of seconds the DLQ retains messages."
  type        = number
  default     = 1209600 # 14 days (max allowed)
}

variable "visibility_timeout_seconds" {
  description = "Visibility timeout for the main queue, in seconds."
  type        = number
  default     = 30
}

variable "cost_center" {
  description = "Cost center code for billing/cost allocation tagging."
  type        = string
  default     = "engineering"
}

variable "owner" {
  description = "Team or individual responsible for this resource."
  type        = string
  default     = "platform-team"
}

variable "tags" {
  description = "Additional tags to merge with the default tag set."
  type        = map(string)
  default     = {}
}
```

---

### `main.tf`

Defines the DLQ and main queue with consistent naming (`local.name_prefix`) and a merged tagging strategy.

```hcl
locals {
  # Consistent naming convention across all queue resources
  name_prefix = "${var.project_name}-${var.environment}-${var.queue_name}"

  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "terraform"
      CostCenter  = var.cost_center
      Owner       = var.owner
      Component   = "messaging"
    },
    var.tags
  )
}

# ---------------------------------------------------------------------------
# Dead-letter queue — must be created first so its ARN can be referenced
# by the main queue's redrive policy.
# ---------------------------------------------------------------------------
resource "aws_sqs_queue" "dlq" {
  name                      = "${local.name_prefix}-dlq"
  message_retention_seconds = var.dlq_message_retention_seconds
  sqs_managed_sse_enabled   = true

  tags = merge(
    local.common_tags,
    {
      Name = "${local.name_prefix}-dlq"
      Role = "dead-letter-queue"
    }
  )
}

# ---------------------------------------------------------------------------
# Main (primary) queue with a redrive policy pointing at the DLQ.
# ---------------------------------------------------------------------------
resource "aws_sqs_queue" "main" {
  name                       = local.name_prefix
  message_retention_seconds = var.message_retention_seconds
  visibility_timeout_seconds = var.visibility_timeout_seconds
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })

  tags = merge(
    local.common_tags,
    {
      Name = local.name_prefix
      Role = "primary-queue"
    }
  )
}

# ---------------------------------------------------------------------------
# Optional but recommended: allow the DLQ to be monitored for redrive
# eligibility back to the source queue (aids operational visibility).
# ---------------------------------------------------------------------------
resource "aws_sqs_queue_redrive_allow_policy" "dlq_redrive_allow" {
  queue_url = aws_sqs_queue.dlq.id

  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.main.arn]
  })
}
```

---

### `outputs.tf`

Exposes both queue URLs (and ARNs, useful for IAM policies/cross-referencing).

```hcl
output "queue_url" {
  description = "URL of the primary SQS queue."
  value       = aws_sqs_queue.main.id
}

output "queue_arn" {
  description = "ARN of the primary SQS queue."
  value       = aws_sqs_queue.main.arn
}

output "dead_letter_queue_url" {
  description = "URL of the dead-letter SQS queue."
  value       = aws_sqs_queue.dlq.id
}

output "dead_letter_queue_arn" {
  description = "ARN of the dead-letter SQS queue."
  value       = aws_sqs_queue.dlq.arn
}
```

---

## Usage

```bash
terraform init
terraform plan -var="max_receive_count=3" -var="environment=prod"
terraform apply
```

## Design Decisions

| Best Practice | Implementation |
|---|---|
| **Consistent naming** | `local.name_prefix` (`<project>-<env>-<queue_name>`) drives both queue names, with a `-dlq` suffix for the dead-letter queue |
| **Cost allocation & ownership tags** | `common_tags` local includes `Project`, `Environment`, `CostCenter`, `Owner`, `ManagedBy`, merged with a `Name`/`Role` per resource, plus an extensible `var.tags` map |
| **Parameterised max receive count** | `var.max_receive_count` with validation bounds (1–1000 per SQS limits) |
| **Outputs** | Both `queue_url`/`dead_letter_queue_url` (plus ARNs for convenience) exposed |
| **Pinned provider version** | `hashicorp/aws ~> 5.0` and `required_version >= 1.5.0` for Terraform core |
| **Encryption** | `sqs_managed_sse_enabled = true` on both queues (SSE-SQS) as a security baseline |
| **DLQ dependency ordering** | Implicit dependency via `aws_sqs_queue.dlq.arn` reference in the redrive policy — no need for explicit `depends_on` |
| **Operational visibility** | `redrive_allow_policy` restricts/permits redrive back from DLQ to the specific source queue |

You can extend this further with a `terraform.tfvars` file per environment, or convert it into a reusable module by parameterizing `aws_region`/provider configuration out of the module itself.