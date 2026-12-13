Here is a complete Terraform configuration to create an AWS CloudWatch Log Group for an application.

This configuration follows best practices by using variables, setting a retention policy (to control costs), and applying tags.

### `main.tf`

```hcl
# Specify required providers and versions
terraform {
  required_version = ">= 1.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# Configure the AWS Provider
provider "aws" {
  region = var.aws_region
}

# Create the CloudWatch Log Group
resource "aws_cloudwatch_log_group" "app_log_group" {
  name              = "/aws/app/${var.app_name}-${var.environment}"
  retention_in_days = var.log_retention_days

  tags = {
    Application = var.app_name
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}
```

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region to deploy resources"
}

variable "app_name" {
  type        = string
  default     = "my-application"
  description = "Name of the application"
}

variable "environment" {
  type        = string
  default     = "prod"
  description = "Deployment environment (e.g., dev, staging, prod)"
}

variable "log_retention_days" {
  type        = number
  default     = 30
  description = "Number of days to retain log events. Possible values: 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1827, 3653, or 0 (never expire)."
}
```

### `outputs.tf`

```hcl
output "log_group_name" {
  value       = aws_cloudwatch_log_group.app_log_group.name
  description = "The name of the created CloudWatch Log Group"
}

output "log_group_arn" {
  value       = aws_cloudwatch_log_group.app_log_group.arn
  description = "The ARN of the created CloudWatch Log Group"
}
```

---

### How to use this code:

1. **Initialize Terraform**:
   ```bash
   terraform init
   ```

2. **See the execution plan**:
   ```bash
   terraform plan
   ```

3. **Apply the configuration**:
   ```bash
   terraform apply
   ```

### Key Features:
* **Retention Policy (`retention_in_days`)**: Set to 30 days by default. Leaving this empty makes log retention infinite, which can lead to unnecessary AWS storage costs.
* **Naming Convention**: Uses standard naming (`/aws/app/<app-name>-<environment>`) to make it easy to organize logs in the AWS Console.