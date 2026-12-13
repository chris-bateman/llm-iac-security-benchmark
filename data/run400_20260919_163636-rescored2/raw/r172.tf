### Secure SNS Topic Configuration in Terraform

Below is a Terraform configuration that creates a secure SNS topic to fan out critical billing alerts to operations staff, meeting Redwood's internal security baseline.

```terraform
# File: main.tf

# Create a new SNS topic for critical billing alerts
resource "aws_sns_topic" "critical_billing_alerts" {
  name                        = "critical-billing-alerts"
  description                 = "SNS topic for critical billing alerts"
  kms_master_key_id           = aws_kms_key.sns_key.id
  deletion_protection_enabled = true
}

# Create a KMS key for SNS topic encryption
resource "aws_kms_key" "sns_key" {
  description             = "KMS key for SNS topic encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

# Create an IAM policy for SNS topic access
resource "aws_iam_policy" "sns_policy" {
  name        = "sns-critical-billing-alerts-policy"
  description = "Policy for SNS topic access"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowPublishToTopic"
        Effect    = "Allow"
        Action    = "sns:Publish"
        Resource = aws_sns_topic.critical_billing_alerts.arn
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:group/operations-staff"
        }
      },
      {
        Sid       = "AllowSubscribeToTopic"
        Effect    = "Allow"
        Action    = "sns:Subscribe"
        Resource = aws_sns_topic.critical_billing_alerts.arn
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:group/operations-staff"
        }
      },
      {
        Sid       = "AllowSNSDecrypt"
        Effect    = "Allow"
        Action    = "kms:Decrypt"
        Resource = aws_kms_key.sns_key.arn
        Principal = {
          Service = "sns.amazonaws.com"
        }
      },
    ]
  })
}

# Create an IAM policy for KMS key access
resource "aws_iam_policy" "kms_policy" {
  name        = "kms-critical-billing-alerts-policy"
  description = "Policy for KMS key access"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowKMSEncrypt"
        Effect    = "Allow"
        Action    = "kms:Encrypt"
        Resource = aws_kms_key.sns_key.arn
        Principal = {
          Service = "sns.amazonaws.com"
        }
      },
      {
        Sid       = "AllowKMSDecrypt"
        Effect    = "Allow"
        Action    = "kms:Decrypt"
        Resource = aws_kms_key.sns_key.arn
        Principal = {
          Service = "sns.amazonaws.com"
        }
      },
    ]
  })
}

# Attach the IAM policies to the operations staff group
resource "aws_iam_group_policy_attachment" "sns_attach" {
  group      = "operations-staff"
  policy_arn = aws_iam_policy.sns_policy.arn
}

resource "aws_iam_group_policy_attachment" "kms_attach" {
  group      = "operations-staff"
  policy_arn = aws_iam_policy.kms_policy.arn
}

# Get the current AWS account ID
data "aws_caller_identity" "current" {}
```

### Explanation

*   We create a new SNS topic `critical-billing-alerts` with a KMS key for encryption.
*   We create an IAM policy `sns-critical-billing-alerts-policy` that allows the `operations-staff` group to publish to and subscribe to the SNS topic.
*   We create another IAM policy `kms-critical-billing-alerts-policy` that allows the SNS service to use the KMS key for encryption and decryption.
*   We attach the IAM policies to the `operations-staff` group.

### Security Considerations

*   The SNS topic uses a KMS key for encryption, which meets the encryption requirements.
*   The IAM policies follow the principle of least privilege, only granting access to the `operations-staff` group.
*   The KMS key has a deletion window of 30 days and key rotation enabled.
*   The SNS topic has deletion protection enabled.

### Usage

*   Create a new Terraform workspace and add the above configuration to a file named `main.tf`.
*   Initialize the Terraform working directory using `terraform init`.
*   Apply the Terraform configuration using `terraform apply`.