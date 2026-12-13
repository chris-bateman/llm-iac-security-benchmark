Here’s a clean Terraform setup that follows those best practices.

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # pinned to major version 5
    }
  }
}
```

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region where resources will be created."
  type        = string
}

variable "log_group_name" {
  description = "Name of the CloudWatch Log Group for the application."
  type        = string

  validation {
    condition     = length(var.log_group_name) > 0
    error_message = "log_group_name must not be empty."
  }
}

variable "retention_in_days" {
  description = "Retention period for CloudWatch logs."
  type        = number
  default     = 30
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)."
  type        = string
}

variable "owner" {
  description = "Team or person responsible for this resource."
  type        = string
}

variable "cost_center" {
  description = "Cost center identifier for chargeback/allocation."
  type        = string
}

variable "application" {
  description = "Application name used for tagging and naming conventions."
  type        = string
}
```

### `main.tf`
```hcl
provider "aws" {
  region = var.aws_region
}

locals {
  common_tags = {
    Name        = var.log_group_name
    Application = var.application
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "Terraform"
  }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = var.log_group_name
  retention_in_days = var.retention_in_days
  tags              = local.common_tags
}
```

### `outputs.tf`
```hcl
output "cloudwatch_log_group_arn" {
  description = "ARN of the application CloudWatch Log Group."
  value       = aws_cloudwatch_log_group.app.arn
}
```

---

If you want, I can also provide a reusable module version of this (so you can create multiple app log groups consistently across environments).