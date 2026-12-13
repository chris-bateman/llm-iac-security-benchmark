# Terraform Configuration: CloudWatch Log Group

Below is a complete, well-structured Terraform configuration following best practices for provider pinning, variable configuration, resource naming, tagging, and outputs.

## File Structure

```
.
├── versions.tf
├── variables.tf
├── main.tf
└── outputs.tf
```

---

## `versions.tf`

Pins the Terraform and AWS provider versions to ensure consistent, reproducible builds.

```hcl
terraform {
  required_version = ">= 1.5.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pinned to major version 5.x for stability
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

## `variables.tf`

Defines all configurable inputs, including validation to catch common misconfigurations early.

```hcl
variable "aws_region" {
  description = "AWS region where resources will be created."
  type        = string
  default     = "us-east-1"
}

variable "application_name" {
  description = "Name of the application. Used for resource naming and tagging."
  type        = string

  validation {
    condition     = length(var.application_name) > 0
    error_message = "The application_name must not be empty."
  }
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "log_group_name" {
  description = "Name of the CloudWatch log group. If not set, a name is generated from application_name and environment."
  type        = string
  default     = null
}

variable "log_retention_in_days" {
  description = "Number of days to retain log events. 0 = never expire."
  type        = number
  default     = 30

  validation {
    condition = contains(
      [0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.log_retention_in_days
    )
    error_message = "log_retention_in_days must be a valid CloudWatch Logs retention value."
  }
}

variable "kms_key_id" {
  description = "Optional KMS key ARN to encrypt log data. Leave null to use default AWS-managed encryption."
  type        = string
  default     = null
}

variable "cost_center" {
  description = "Cost center identifier for billing/cost allocation tagging."
  type        = string
}

variable "owner" {
  description = "Team or individual responsible for this resource (for tagging/ownership)."
  type        = string
}

variable "additional_tags" {
  description = "Additional tags to apply to all resources."
  type        = map(string)
  default     = {}
}
```

---

## `main.tf`

Creates the CloudWatch log group with consistent naming and a merged tag set.

```hcl
locals {
  # Consistent naming convention: <app>-<environment>-<resource-type>
  name_prefix = "${var.application_name}-${var.environment}"

  # Fallback log group name if not explicitly provided
  log_group_name = coalesce(var.log_group_name, "/${var.application_name}/${var.environment}/application")

  # Centralized, merged tag set for cost allocation & ownership tracking
  common_tags = merge(
    {
      Name        = "${local.name_prefix}-log-group"
      Application = var.application_name
      Environment = var.environment
      CostCenter  = var.cost_center
      Owner       = var.owner
      ManagedBy   = "Terraform"
    },
    var.additional_tags
  )
}

resource "aws_cloudwatch_log_group" "app" {
  name              = local.log_group_name
  retention_in_days = var.log_retention_in_days
  kms_key_id        = var.kms_key_id

  tags = local.common_tags
}
```

---

## `outputs.tf`

Exposes the log group ARN (and a couple of other useful attributes) for use by other modules/resources.

```hcl
output "log_group_arn" {
  description = "ARN of the CloudWatch log group."
  value       = aws_cloudwatch_log_group.app.arn
}

output "log_group_name" {
  description = "Name of the CloudWatch log group."
  value       = aws_cloudwatch_log_group.app.name
}

output "log_group_id" {
  description = "ID of the CloudWatch log group (same as name for this resource type)."
  value       = aws_cloudwatch_log_group.app.id
}
```

---

## Example `terraform.tfvars`

```hcl
application_name       = "checkout-service"
environment             = "prod"
cost_center             = "CC-1234"
owner                   = "platform-team"
log_retention_in_days   = 90

additional_tags = {
  Project = "e-commerce-platform"
}
```

---

## Key Best Practices Applied

| Practice | Implementation |
|---|---|
| **Provider pinning** | `required_version` and `required_providers` constrain Terraform and AWS provider to safe ranges. |
| **Consistent naming** | `local.name_prefix` builds names as `<app>-<environment>-...`; log group path defaults to `/<app>/<environment>/application`. |
| **Configurable log group name** | `log_group_name` variable with a sensible auto-generated default via `coalesce()`. |
| **Cost allocation/ownership tags** | `CostCenter`, `Owner`, `Application`, `Environment`, and `ManagedBy` tags applied consistently; extensible via `additional_tags`. |
| **Output exposure** | `log_group_arn`, `log_group_name`, and `log_group_id` outputs for downstream module consumption (e.g., IAM policies, subscription filters). |
| **Input validation** | Validation blocks prevent invalid `environment` and `log_retention_in_days` values at plan time. |
| **Encryption support** | Optional `kms_key_id` variable to enable log encryption without forcing it. |
| **Separation of concerns** | Split into `versions.tf`, `variables.tf`, `main.tf`, `outputs.tf` for readability and maintainability. |

This structure is easily extended into a reusable module by adding a `module` block reference or publishing it to a private registry.