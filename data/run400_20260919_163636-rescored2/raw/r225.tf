**CloudWatch Log Group Configuration in Terraform**
=====================================================

Below is an example Terraform configuration that creates a CloudWatch log group for an application, following general infrastructure best practices.

```terraform
# File: main.tf

# Specify the provider and version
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

# Input variable for log group name
variable "log_group_name" {
  type        = string
  description = "The name of the CloudWatch log group"
}

# Create a CloudWatch log group
resource "aws_cloudwatch_log_group" "app_log_group" {
  name          = var.log_group_name
  description   = "Log group for application logs"
  tags = {
    Environment = "production"
    Application = "my-app"
    ManagedBy  = "terraform"
    Owner       = "dev-team"
  }
}

# Output the log group ARN
output "log_group_arn" {
  value       = aws_cloudwatch_log_group.app_log_group.arn
  description = "The ARN of the CloudWatch log group"
}
```

**Example Usage**
---------------

To use this configuration, create a `terraform.tfvars` file with the following content:

```terraform
# File: terraform.tfvars

log_group_name = "my-app-log-group"
```

Then, run the following commands to initialize, plan, and apply the Terraform configuration:

```bash
terraform init
terraform plan
terraform apply
```

**Best Practices Explained**
---------------------------

*   **Consistent Resource Naming**: The log group name is defined as a configurable input variable `log_group_name`.
*   **Descriptive Tags**: The log group is tagged with descriptive information for cost allocation and ownership, including `Environment`, `Application`, `ManagedBy`, and `Owner`.
*   **Configurable Input Variable**: The log group name is defined as a configurable input variable `log_group_name`, allowing for easy customization.
*   **Exposed Output**: The log group ARN is exposed as an output `log_group_arn`, making it easy to reference in other Terraform configurations or scripts.
*   **Pinned Provider Version**: The AWS provider version is pinned to a specific range (`>= 4.0.0`) to ensure consistent and predictable behavior.