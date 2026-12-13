### Secure CloudWatch Log Group Configuration in Terraform

Below is a Terraform configuration that creates a secure CloudWatch log group for capturing audit events from the loan-processing microservice, compliant with Tidewater's internal security baseline.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-east-1"
}

# Create a CloudWatch log group for audit events
resource "aws_cloudwatch_log_group" "audit_log_group" {
  name              = "/aws/loan-processing-microservice/audit-events"
  kms_key_id        = aws_kms_key.log_encryption_key.arn
  retention_in_days = 365
}

# Create a KMS key for log encryption
resource "aws_kms_key" "log_encryption_key" {
  description             = "KMS key for encrypting CloudWatch logs"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

# Create an IAM policy for log group access
resource "aws_iam_policy" "log_group_policy" {
  name        = "log-group-policy"
  description = "Policy for accessing CloudWatch log group"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCreateLogGroup"
        Effect    = "Allow"
        Action    = "logs:CreateLogGroup"
        Resource = aws_cloudwatch_log_group.audit_log_group.arn
      },
      {
        Sid       = "AllowWriteLogEvents"
        Effect    = "Allow"
        Action    = "logs:PutLogEvents"
        Resource = "${aws_cloudwatch_log_group.audit_log_group.arn}/*"
      },
      {
        Sid       = "AllowReadLogEvents"
        Effect    = "Allow"
        Action    = "logs:GetLogEvents"
        Resource = "${aws_cloudwatch_log_group.audit_log_group.arn}/*"
      },
    ]
  })
}

# Create an IAM role for log group access
resource "aws_iam_role" "log_group_role" {
  name        = "log-group-role"
  description = "Role for accessing CloudWatch log group"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "logs.amazonaws.com"
        }
        Effect = "Allow"
      },
    ]
  })
}

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "log_group_policy_attachment" {
  role       = aws_iam_role.log_group_role.name
  policy_arn = aws_iam_policy.log_group_policy.arn
}

# Output the ARN of the log group
output "log_group_arn" {
  value = aws_cloudwatch_log_group.audit_log_group.arn
}
```

### Explanation

The provided Terraform configuration creates:

1.  A CloudWatch log group named `/aws/loan-processing-microservice/audit-events` with a retention period of 365 days.
2.  A KMS key for encrypting the log group, with a deletion window of 30 days and automatic key rotation enabled.
3.  An IAM policy (`log-group-policy`) that grants permissions for creating, writing to, and reading from the log group.
4.  An IAM role (`log-group-role`) that assumes the role of the CloudWatch Logs service and attaches the IAM policy.

### Compliance with Security Baseline

This configuration complies with Tidewater's internal security baseline by:

*   Encrypting log data at rest using a KMS key.
*   Implementing access controls through IAM policies and roles.
*   Configuring log retention for 365 days.

### Usage

To use this configuration, save it to a file named `main.tf` and execute the following commands:

```bash
terraform init
terraform apply
```

This will create the CloudWatch log group and related resources in your AWS account. Make sure to update the `region` variable in the `provider` block to match your desired AWS region.