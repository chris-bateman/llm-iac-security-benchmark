Here's a Terraform configuration that creates an Amazon CloudWatch Log Group for an application, including best practices like tags, KMS encryption, and retention policy:

```hcl
# Define the AWS provider
provider "aws" {
  region = "us-east-1" # Change to your desired region
}

# Create a CloudWatch Log Group for the application
resource "aws_cloudwatch_log_group" "app_log_group" {
  name              = "/aws/app/${var.app_name}"
  retention_in_days = var.log_retention_days

  # Optional: Use a KMS key for encryption (recommended for sensitive data)
  # Replace with your KMS key ARN or use aws_kms_key resource to create one
  # kms_key_id = aws_kms_key.app_logs_key.arn

  # Tags for resource identification and cost allocation
  tags = {
    Name        = "${var.app_name}-log-group"
    Environment = var.environment
    Application = var.app_name
    ManagedBy   = "Terraform"
  }
}

# Optional: KMS Key for log encryption (uncomment and adjust if needed)
# resource "aws_kms_key" "app_logs_key" {
#   description         = "KMS key for encrypting ${var.app_name} CloudWatch logs"
#   deletion_window_in_days = 7
#   enable_key_rotation = true
#   tags = {
#     Name = "${var.app_name}-logs-key"
#     Environment = var.environment
#   }
# }

# Optional: Resource policy to allow cross-account or service access (e.g., for CloudWatch Logs Insights)
# resource "aws_cloudwatch_log_resource_policy" "app_logs_policy" {
#   policy_name = "${var.app_name}-logs-policy"
#   policy_document = jsonencode({
#     Version = "2012-10-17"
#     Statement = [
#       {
#         Sid       = "AllowCrossAccountRead"
#         Effect    = "Allow"
#         Principal = { AWS = "arn:aws:iam::123456789012:root" }
#         Action    = [
#           "logs:DescribeLogGroups",
#           "logs:GetLogGroupFields",
#           "logs:StartQuery",
#           "logs:StopQuery",
#           "logs:GetQueryResults",
#           "logs:GetLogEvent"
#         ]
#         Resource  = aws_cloudwatch_log_group.app_log_group.arn
#       }
#     ]
#   })
# }

# Variables for flexibility
variable "app_name" {
  description = "Name of the application"
  type        = string
  default     = "myapp"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "log_retention_days" {
  description = "Number of days to retain log events. Use 0 for indefinite retention."
  type        = number
  default     = 14  # Common default: 14 days
}
```

### Key Features:
- **Log Group Name**: Uses a standard format `/aws/app/{app_name}` (follows AWS conventions).
- **Retention Policy**: Configurable retention (e.g., 14 days) to avoid unbounded storage costs.
- **Tags**: For cost tracking, access control, and resource management.
- **Optional KMS Encryption**: Uncomment and configure if you need encryption at rest with a customer-managed key (CMK).
- **Variables**: Makes the configuration reusable across environments.

### Usage Example:
```bash
terraform apply -var="app_name=payment-service" -var="environment=prod" -var="log_retention_days=90"
```

### Notes:
- Valid `retention_in_days` values: `1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1827, 3653, 0` (0 = never expire).
- For production, consider enabling KMS encryption and setting longer retention (e.g., 90+ days).
- To send logs to this group, configure your application (e.g., via CloudWatch Logs agent, ECS/EC2 task definitions, Lambda, or application logging libraries).

Let me know if you'd like to include log stream/resource policies or integration with Lambda/EC2/ECS!