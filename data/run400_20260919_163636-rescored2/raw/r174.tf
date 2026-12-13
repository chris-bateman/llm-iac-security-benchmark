**Secure CloudWatch Log Group Configuration in Terraform**
===========================================================

Below is an example Terraform configuration that creates a CloudWatch log group with a KMS key, sets a retention period, and attaches a resource-based policy to restrict access.

### Prerequisites

*   AWS Provider configured with Terraform
*   KMS key created (can be created using Terraform as well)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for log encryption
resource "aws_kms_key" "log_encryption_key" {
  description             = "KMS key for CloudWatch log encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

# Create a CloudWatch log group
resource "aws_cloudwatch_log_group" "application_logs" {
  name              = "/application/logs"
  retention_in_days = 30 # Set retention period to 30 days
  kms_key_id        = aws_kms_key.log_encryption_key.arn
}

# Create a CloudWatch log group policy
resource "aws_cloudwatch_log_resource_policy" "log_group_policy" {
  policy_name = "log-group-policy"
  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "Allow logging from specific services"
        Effect    = "Allow"
        Action    = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
        ]
        Resource = aws_cloudwatch_log_group.application_logs.arn
        Principal = {
          Service = "logs.${aws_region}.amazonaws.com"
        }
      },
      {
        Sid       = "Allow read access from specific IAM roles"
        Effect    = "Allow"
        Action    = [
          "logs:GetLogRecord",
          "logs:GetLogEvents",
          "logs:GetLogRecord",
          "logs:GetLogEvents",
          "logs:GetLogRecord",
          "logs:GetLogEvents",
        ]
        Resource = aws_cloudwatch_log_group.application_logs.arn
        Principal = {
          AWS = ["arn:aws:iam::123456789012:role/allowed-role"]
        }
      }
    ]
  })
}
```

### Explanation

*   We create a KMS key using `aws_kms_key` to encrypt the log group.
*   The `aws_cloudwatch_log_group` resource creates a CloudWatch log group with a specified retention period (30 days in this example) and associates it with the KMS key.
*   The `aws_cloudwatch_log_resource_policy` resource creates a resource-based policy for the log group. This policy allows:
    *   Specific AWS services (in this case, CloudWatch Logs) to create log streams and put log events into the log group.
    *   Specific IAM roles (replace `arn:aws:iam::123456789012:role/allowed-role` with the actual ARN of the allowed role) to read log events from the log group.

### Security Best Practices

*   **Encryption**: The log group is encrypted using a KMS key, which ensures that log data is protected at rest.
*   **Retention period**: The log group has a retention period of 30 days, which limits the exposure of log data in case of a security incident.
*   **Access control**: The resource-based policy restricts access to the log group, allowing only specific services and IAM roles to read or write log events.

### Notes

*   Make sure to replace `arn:aws:iam::123456789012:role/allowed-role` with the actual ARN of the IAM role that should have read access to the log group.
*   Update the `region` variable in the `provider` block to match your AWS region.
*   Run `terraform init` and `terraform apply` to deploy this configuration.