Here's a secure Terraform configuration that creates a CloudWatch Log Group with encryption, retention policy, and a restrictive resource-based policy following AWS security best practices:

```hcl
# 1. Create a KMS Key for encrypting the log group
# Use a customer-managed KMS key (CMK) instead of AWS-managed keys for better control
resource "aws_kms_key" "log_encryption_key" {
  description             = "KMS key for encrypting application CloudWatch logs"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
}

# KMS Key policy to allow necessary access while following least privilege
data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid       = "Enable IAM User Permissions"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "Allow CloudWatch Logs to use the key"
    effect    = "Allow"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }
  }

  statement {
    sid       = "Allow cross-account log delivery (if needed)"
    effect    = "Allow"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::123456789012:root"] # Replace with trusted account ID if needed
    }
    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = ["123456789012"] # Replace with trusted account ID
    }
  }
}

# 2. Create the KMS Key Alias for easier reference
resource "aws_kms_alias" "log_encryption_key_alias" {
  name          = "alias/application-logs-key"
  target_key_id = aws_kms_key.log_encryption_key.key_id
}

# 3. Create the CloudWatch Log Group with encryption and retention
resource "aws_cloudwatch_log_group" "application_logs" {
  name              = "/app/${var.app_name}/application"
  retention_in_days = var.log_retention_days

  # Encrypt with the customer-managed KMS key
  kms_key_id = aws_kms_key.log_encryption_key.arn

  tags = {
    Name        = "${var.app_name}-application-logs"
    Environment = var.environment
    ManagedBy   = "Terraform"
    Secure      = "true"
  }
}

# 4. Resource-based policy for the log group
# Follows least privilege: only allow specific services/roles to write, and restrict read access
data "aws_iam_policy_document" "log_group_policy" {
  statement {
    sid       = "AllowLogDeliveryFromApp"
    effect    = "Allow"
    actions   = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams"
    ]
    resources = ["${aws_cloudwatch_log_group.application_logs.arn}:*"]

    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = [aws_cloudwatch_log_group.application_logs.arn]
    }
  }

  statement {
    sid       = "AllowLogDeliveryFromLambda"
    effect    = "Allow"
    actions   = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams"
    ]
    resources = ["${aws_cloudwatch_log_group.application_logs.arn}:*"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:lambda:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:function:${var.app_name}-*"]
    }
  }

  statement {
    sid       = "AllowLogReaders"
    effect    = "Allow"
    actions   = [
      "logs:DescribeLogGroups",
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:GetLogGroupFields"
    ]
    resources = [aws_cloudwatch_log_group.application_logs.arn]

    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.log_reader_role.arn]
    }
  }

  statement {
    sid       = "DenyUnencryptedTransport"
    effect    = "Deny"
    actions   = ["logs:PutLogEvents", "logs:CreateLogStream"]
    resources = ["${aws_cloudwatch_log_group.application_logs.arn}:*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "log_group_policy" {
  policy_name = "${var.app_name}-log-policy"
  policy_document = data.aws_iam_policy_document.log_group_policy.json
}

# 5. Optional: IAM role for log readers (e.g., for security team or analysis tools)
resource "aws_iam_role" "log_reader_role" {
  name = "${var.app_name}-log-reader-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })

  tags = {
    Name        = "${var.app_name}-log-reader-role"
    Environment = var.environment
  }
}

# 6. Attach read-only policy to the log reader role
resource "aws_iam_role_policy_attachment" "log_reader_policy" {
  role       = aws_iam_role.log_reader_role.name
  policy_arn = aws_iam_policy.log_reader_policy.arn
}

resource "aws_iam_policy" "log_reader_policy" {
  name        = "${var.app_name}-log-reader-policy"
  description = "Policy to allow reading application logs"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "logs:DescribeLogGroups",
          "logs:GetLogEvents",
          "logs:FilterLogEvents",
          "logs:GetLogGroupFields"
        ],
        Resource = [
          aws_cloudwatch_log_group.application_logs.arn,
          "${aws_cloudwatch_log_group.application_logs.arn}:*"
        ]
      }
    ]
  })

  tags = {
    Name        = "${var.app_name}-log-reader-policy"
    Environment = var.environment
  }
}

# 7. Data sources for dynamic values
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Variables for configuration
variable "app_name" {
  description = "Name of the application"
  type        = string
  default     = "myapp"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "log_retention_days" {
  description = "Log retention period in days (recommended: 90 for prod, 30 for dev)"
  type        = number
  default     = 90
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 180, 365, 400, 545, 731, 1827, 3653], var.log_retention_days)
    error_message = "Log retention must be one of the allowed values: 1, 3, 5, 7, 14, 30, 60, 90, 180, 365, 400, 545, 731, 1827, 3653 days."
  }
}
```

## Security Best Practices Implemented

1. **KMS Encryption**:
   - Uses a customer-managed KMS key (CMK) instead of AWS-managed keys
   - Enables key rotation
   - Sets a 30-day deletion window to prevent accidental deletion
   - Restricts KMS key policy to least-privilege access

2. **Log Retention**:
   - Sets a finite retention period (default 90 days for production)
   - Uses AWS-approved retention values
   - Prevents indefinite log storage that could increase data exposure risk

3. **Resource-Based Policy**:
   - Restricts write access to specific services (CloudWatch Logs, Lambda)
   - Uses ARN conditions to limit access to specific log groups
   - Denies unencrypted transport (`aws:SecureTransport = false`)
   - Separates read and write permissions with least-privilege roles

4. **Additional Security Measures**:
   - Secure transport enforcement
   - Role separation for log readers
   - Proper tagging for auditing and compliance
   - No hardcoded account IDs (uses dynamic references where possible)

## Usage Notes

- Replace the cross-account principal ARN (`arn:aws:iam::123456789012:root`) with your actual trusted account ID if needed
- Adjust `app_name`, `environment`, and `log_retention_days` variables as needed
- For Lambda functions, ensure the function's execution role has the necessary permissions to write logs
- Consider adding more restrictive conditions (e.g., `aws:PrincipalOrgID`) if using AWS Organizations

This configuration meets AWS security best practices for CloudWatch Logs and provides a strong foundation for secure logging in your application.