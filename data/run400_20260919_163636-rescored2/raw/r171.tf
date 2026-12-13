**Secure SNS Topic Configuration with Terraform**
=====================================================

Below is an example Terraform configuration that creates an SNS topic with an email subscription, enabling server-side encryption using a KMS key, and restricting publish and subscribe permissions via a least-privilege topic policy.

### Prerequisites

*   AWS Provider configured with Terraform
*   Existing KMS key for encryption (or create a new one)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for SNS topic encryption
resource "aws_kms_key" "sns_encryption_key" {
  description             = "KMS key for SNS topic encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

# Create an SNS topic
resource "aws_sns_topic" "example_topic" {
  name = "example-sns-topic"
}

# Create an SNS topic policy
resource "aws_sns_topic_policy" "example_topic_policy" {
  topic_arn = aws_sns_topic.example_topic.arn
  policy    = data.aws_iam_policy_document.example_topic_policy.json
}

# Define the SNS topic policy document
data "aws_iam_policy_document" "example_topic_policy" {
  statement {
    sid       = "1"
    effect    = "Allow"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.example_topic.arn]

    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.example_publisher.arn]
    }
  }

  statement {
    sid       = "2"
    effect    = "Allow"
    actions   = ["SNS:Subscribe"]
    resources = [aws_sns_topic.example_topic.arn]

    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.example_subscriber.arn]
    }
  }
}

# Create an IAM role for publishing to the SNS topic
resource "aws_iam_role" "example_publisher" {
  name        = "example-sns-publisher"
  description = "Role for publishing to the SNS topic"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "sns.amazonaws.com"
        }
        Effect = "Allow"
      }
    ]
  })
}

# Create an IAM role for subscribing to the SNS topic
resource "aws_iam_role" "example_subscriber" {
  name        = "example-sns-subscriber"
  description = "Role for subscribing to the SNS topic"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "sns.amazonaws.com"
        }
        Effect = "Allow"
      }
    ]
  })
}

# Create an email subscription
resource "aws_sns_subscription" "example_subscription" {
  topic_arn = aws_sns_topic.example_topic.arn
  protocol  = "email"
  endpoint  = "recipient@example.com"
}

# Enable server-side encryption on the SNS topic using the KMS key
resource "aws_sns_topic_encryption" "example_topic_encryption" {
  topic_arn = aws_sns_topic.example_topic.arn
  kms_master_key_arn = aws_kms_key.sns_encryption_key.arn
}
```

### Explanation

*   The configuration creates a KMS key for encrypting the SNS topic.
*   It creates an SNS topic and an SNS topic policy that allows publishing and subscribing to the topic.
*   Two IAM roles are created: one for publishing to the SNS topic and another for subscribing to it. These roles are assumed by the SNS service.
*   An email subscription is created for the SNS topic.
*   Server-side encryption is enabled on the SNS topic using the KMS key.

### Security Best Practices

*   **Least Privilege**: The SNS topic policy grants only the necessary permissions to the publisher and subscriber roles, following the principle of least privilege.
*   **Encryption**: Server-side encryption is enabled on the SNS topic using a KMS key.
*   **Dynamic Configuration**: The configuration avoids hard-coded ARNs or account IDs in IAM conditions, making it more flexible and reusable across different environments.

### Example Usage

To deploy this configuration, save it to a file (e.g., `main.tf`) and run the following commands:

```bash
terraform init
terraform apply
```

This will create the necessary resources in your AWS account. Make sure to update the `recipient@example.com` email address in the `aws_sns_subscription` resource to a valid email address.