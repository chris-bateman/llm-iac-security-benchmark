Here's a Terraform configuration that follows infrastructure best practices for creating a CloudWatch Log Group:

```hcl
# Pin the AWS provider version for stability and reproducibility
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pin to major version 5.x; adjust as needed
    }
  }
}

# Provider configuration (adjust region as needed)
provider "aws" {
  region = var.aws_region
}

# Input variable for log group name with validation
variable "log_group_name" {
  description = "The name of the CloudWatch log group"
  type        = string
  default     = "/app/my-application"

  validation {
    condition     = can(regex("^/([a-zA-Z0-9._-]+/)*[a-zA-Z0-9._-]+$", var.log_group_name))
    error_message = "Log group name must match the required format (e.g., /app/my-app)."
  }
}

# Input variable for AWS region (defaults to us-east-1)
variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "us-east-1"
}

# Input variable for tags to support cost allocation and ownership
variable "tags" {
  description = "Common tags for all resources"
  type        = map(string)
  default = {
    Environment = "production"
    Owner       = "platform-team"
    Service     = "my-application"
    ManagedBy   = "terraform"
  }
}

# CloudWatch Log Group resource
resource "aws_cloudwatch_log_group" "app" {
  name              = var.log_group_name
  retention_in_days = 30 # Retention period: adjust as per compliance/policy (e.g., 30, 90, 180, 365, or "never")

  tags = merge(var.tags, {
    Name = "${var.log_group_name}-log-group"
  })
}

# Output the log group ARN for use in other modules or documentation
output "log_group_arn" {
  description = "The ARN of the CloudWatch log group"
  value       = aws_cloudwatch_log_group.app.arn
}
```

### Key Best Practices Applied:
- **Version Pinning**: `terraform.required_providers` pins AWS provider to `~> 5.0` for stability.
- **Input Variables**: `log_group_name` is configurable with regex validation; `tags` supports cost allocation.
- **Consistent Naming**: Log group name uses standard prefix (e.g., `/app/...`); `Name` tag derived from log group name.
- **Tagging Strategy**: Tags include `Environment`, `Owner`, `Service`, `ManagedBy`, and `Name` for cost tracking and ownership.
- **Retention Policy**: Explicit `retention_in_days` set (adjust per policy); avoids indefinite retention.
- **Output Exposure**: `log_group_arn` outputs the ARN for cross-module referencing (e.g., for IAM policies or Lambda subscriptions).
- **Idempotency & Safety**: Uses `merge()` to avoid overwriting user-provided tags; avoids hardcoded values.

### Usage Example:
```bash
# Default (uses defaults)
terraform apply

# Custom log group name and tags
terraform apply -var="log_group_name=/app/payment-service" \
                -var="tags={Environment='staging', Owner='payments-team'}"
```

> 💡 **Note**: Adjust `retention_in_days` and `default tags` to match your organization’s policies. For sensitive environments, consider adding `kms_key_id` for encryption.