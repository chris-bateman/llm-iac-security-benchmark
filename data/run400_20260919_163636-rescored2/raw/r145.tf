Here is a production-ready Terraform configuration designed following infrastructure best practices. 

You can put this configuration in a single file (`main.tf`) or split it across standard Terraform files (`versions.tf`, `variables.tf`, `main.tf`, `outputs.tf`).

```hcl
# ==============================================================================
# Terraform & Provider Settings
# ==============================================================================
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Version pinned to prevent breaking changes
    }
  }
}

provider "aws" {
  # AWS Region can be provided here or via the AWS_REGION environment variable
}

# ==============================================================================
# Input Variables
# ==============================================================================
variable "log_group_name" {
  description = "The name of the CloudWatch Log Group"
  type        = string
  default     = "/aws/app/my-application"
}

variable "retention_in_days" {
  description = "Number of days to retain log events. Default is 30 days to optimize storage costs."
  type        = number
  default     = 30
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "production"
}

variable "owner" {
  description = "Team or individual responsible for this resource"
  type        = string
  default     = "application-team"
}

variable "cost_center" {
  description = "Cost allocation tag for tracking infrastructure expenditures"
  type        = string
  default     = "engineering-101"
}

variable "additional_tags" {
  description = "A map of extra tags to append to the resource"
  type        = map(string)
  default     = {}
}

# ==============================================================================
# Resources
# ==============================================================================
resource "aws_cloudwatch_log_group" "app_log_group" {
  name              = var.log_group_name
  retention_in_days = var.retention_in_days

  # Merging standard required tags with optional custom tags
  tags = merge(
    {
      Name        = var.log_group_name
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
    },
    var.additional_tags
  )
}

# ==============================================================================
# Outputs
# ==============================================================================
output "log_group_arn" {
  description = "The Amazon Resource Name (ARN) specifying the created CloudWatch log group"
  value       = aws_cloudwatch_log_group.app_log_group.arn
}

output "log_group_name" {
  description = "The name of the CloudWatch log group"
  value       = aws_cloudwatch_log_group.app_log_group.name
}
```

---

### Highlights of Best Practices Applied:
1. **Provider Pinning**: The `aws` provider is constrained to `~> 5.0` in the `required_providers` block to protect against accidental breaking updates when running `terraform init -upgrade`.
2. **Explicit Log Retention**: Defined `retention_in_days` to prevent AWS from defaulting to "Never Expire", which avoids unexpected CloudWatch storage charges.
3. **Structured Tagging Architecture**: Includes standard tags required for enterprise setups:
   * **Cost Allocation**: `CostCenter`
   * **Ownership**: `Owner`
   * **Environment Isolation**: `Environment`
   * **Automation Tracking**: `ManagedBy = "Terraform"`
4. **Flexible Variable Inputs**: `log_group_name` and tag attributes are exposed as variables with reasonable defaults.
5. **Constructive Output**: Exposes the `log_group_arn` (and `name`) so other Terraform modules (e.g., ECS, Lambda, IAM policies) can easily reference it without hardcoding.