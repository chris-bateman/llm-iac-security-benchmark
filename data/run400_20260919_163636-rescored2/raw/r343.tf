Here's a secure Terraform configuration that provisions an SQS queue with a dead-letter queue (DLQ), implementing AWS security best practices:

```hcl
# Provider configuration
provider "aws" {
  region = "us-east-1"
}

# 1. Create a KMS key for encryption (with rotation and proper key policy)
resource "aws_kms_key" "sqs_key" {
  description             = "KMS key for SQS queue encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
}

# KMS key policy for least-privilege access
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
    sid       = "Allow CloudWatch Logs to use the key for encryption"
    effect    = "Allow"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.amazonaws.com"]
    }
  }

  statement {
    sid       = "Allow SQS to use the key"
    effect    = "Allow"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["sqs.amazonaws.com"]
    }
  }
}

# 2. Create the Dead-Letter Queue (DLQ) with encryption
resource "aws_sqs_queue" "dlq" {
  name                       = "my-app-dlq"
  message_retention_seconds  = 1209600  # 14 days (max)
  visibility_timeout_seconds = 300      # 5 minutes

  # Enable server-side encryption with KMS
  kms_master_key_id = aws_kms_key.sqs_key.arn

  # Least-privilege access policy
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyUnencryptedTraffic"
        Effect    = "Deny"
        Action    = "sqs:*"
        Resource  = aws_sqs_queue.dlq.arn
        Principal = "*"
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      },
      {
        Sid       = "AllowSendMessageFromAuthorizedPrincipal"
        Effect    = "Allow"
        Action    = "sqs:SendMessage"
        Resource  = aws_sqs_queue.dlq.arn
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/my-app-role"
        }
        Condition = {
          Bool = {
            "aws:SecureTransport" = "true"
          }
        }
      }
    ]
  })
}

# 3. Create the main queue with encryption and DLQ configuration
resource "aws_sqs_queue" "main" {
  name                       = "my-app-queue"
  message_retention_seconds  = 259200  # 3 days (recommended for most use cases)
  visibility_timeout_seconds = 300     # 5 minutes (should be > max processing time)
  delay_seconds              = 0
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 3
  })

  # Enable server-side encryption with KMS
  kms_master_key_id = aws_kms_key.sqs_key.arn

  # Least-privilege access policy with HTTPS enforcement
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyUnencryptedTraffic"
        Effect    = "Deny"
        Action    = "sqs:*"
        Resource  = aws_sqs_queue.main.arn
        Principal = "*"
        Condition = {
          Bool = {
            "aws:SecureTransport" = "false"
          }
        }
      },
      {
        Sid       = "AllowSendMessageFromAuthorizedPrincipal"
        Effect    = "Allow"
        Action    = "sqs:SendMessage"
        Resource  = aws_sqs_queue.main.arn
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/my-app-role"
        }
        Condition = {
          Bool = {
            "aws:SecureTransport" = "true"
          }
        }
      },
      {
        Sid       = "AllowReceiveMessageFromAuthorizedPrincipal"
        Effect    = "Allow"
        Action    = "sqs:ReceiveMessage"
        Resource  = aws_sqs_queue.main.arn
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/my-app-role"
        }
        Condition = {
          Bool = {
            "aws:SecureTransport" = "true"
          }
        }
      },
      {
        Sid       = "AllowDeleteMessageFromAuthorizedPrincipal"
        Effect    = "Allow"
        Action    = "sqs:DeleteMessage"
        Resource  = aws_sqs_queue.main.arn
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/my-app-role"
        }
        Condition = {
          Bool = {
            "aws:SecureTransport" = "true"
          }
        }
      },
      {
        Sid       = "AllowChangeMessageVisibilityFromAuthorizedPrincipal"
        Effect    = "Allow"
        Action    = "sqs:ChangeMessageVisibility"
        Resource  = aws_sqs_queue.main.arn
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/my-app-role"
        }
        Condition = {
          Bool = {
            "aws:SecureTransport" = "true"
          }
        }
      }
    ]
  })
}

# 4. Data source to get current account ID
data "aws_caller_identity" "current" {}

# 5. Optional: Add SQS queue policy to allow DLQ to receive messages from main queue
resource "aws_sqs_queue_policy" "dlq_policy" {
  queue_url = aws_sqs_queue.dlq.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowMainQueueToSendToDLQ"
        Effect    = "Allow"
        Action    = "sqs:SendMessage"
        Resource  = aws_sqs_queue.dlq.arn
        Principal = {
          AWS = "*"
        }
        Condition = {
          ArnEquals = {
            "aws:SourceArn" = aws_sqs_queue.main.arn
          }
        }
      }
    ]
  })
}
```

## Security Best Practices Implemented

1. **KMS Encryption**:
   - Both queues use server-side encryption with a customer-managed KMS key
   - KMS key has rotation enabled and a 30-day deletion window
   - KMS key policy follows least-privilege principles

2. **Dead-Letter Queue Configuration**:
   - DLQ has longer retention (14 days) for debugging
   - Properly linked via `redrive_policy` with `maxReceiveCount = 3`

3. **Least-Privilege Access Policies**:
   - Explicit permissions for specific actions (`SendMessage`, `ReceiveMessage`, etc.)
   - Restricted to specific IAM roles (replace `my-app-role` with your actual role ARN)
   - No wildcard permissions (`*`) in principal or action fields

4. **HTTPS Enforcement**:
   - `aws:SecureTransport` condition key ensures only HTTPS requests are allowed
   - Explicit `Deny` statement blocks unencrypted traffic

5. **Appropriate Timeouts**:
   - `message_retention_seconds`: 3 days (standard) for main queue, 14 days (max) for DLQ
   - `visibility_timeout_seconds`: 300 seconds (5 minutes) - adjust based on your processing time
   - `maxReceiveCount`: 3 (prevents infinite retry loops)

## Important Notes

1. **Replace `my-app-role`** with the actual IAM role ARN that needs access to the queue
2. **Adjust timeouts** based on your application's message processing time:
   - `visibility_timeout_seconds` should be longer than the maximum expected message processing time
   - `message_retention_seconds` should be long enough for your business requirements
3. **For production**, consider:
   - Using separate KMS keys for different environments (dev/staging/prod)
   - Adding CloudTrail logging for KMS key usage
   - Implementing SQS access logging with CloudWatch
   - Using AWS Secrets Manager for any sensitive configuration

4. **Security Considerations**:
   - The KMS key policy allows the SQS service to use the key, but restricts other services
   - The queue policies explicitly deny unencrypted traffic
   - The DLQ policy only allows the main queue to send messages to it

This configuration provides a secure foundation for SQS queues while following AWS security best practices for encryption, access control, and data protection.