# Secure SNS Topic for Critical Billing Alerts

Below is a Terraform configuration for an SNS topic that meets a typical hardened security baseline: encryption at rest with a customer-managed KMS key (with rotation), a restrictive topic access policy (deny non-SSL, scope publish/subscribe to intended principals), delivery status logging, and least-privilege IAM for logging roles. Adjust account IDs, ARNs, and email/subscriber endpoints as needed.

```hcl
###############################################
# variables.tf
###############################################
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "production"
}

variable "account_id" {
  description = "AWS Account ID that owns this topic"
  type        = string
}

variable "allowed_publisher_role_arns" {
  description = "IAM role ARNs allowed to publish to the billing alerts topic (e.g., billing service role)"
  type        = list(string)
}

variable "ops_team_email_addresses" {
  description = "Email addresses of operations staff to subscribe to critical billing alerts"
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default = {
    Project     = "redwood-notifications"
    Owner       = "devops"
    DataClass   = "internal-billing"
  }
}

###############################################
# kms.tf - Customer-managed key for SNS encryption
###############################################
data "aws_caller_identity" "current" {}

resource "aws_kms_key" "sns_billing_alerts" {
  description             = "CMK for encrypting SNS billing alerts topic"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json

  tags = merge(var.tags, {
    Name = "redwood-sns-billing-alerts-cmk"
  })
}

resource "aws_kms_alias" "sns_billing_alerts" {
  name          = "alias/redwood-sns-billing-alerts"
  target_key_id = aws_kms_key.sns_billing_alerts.key_id
}

data "aws_iam_policy_document" "kms_key_policy" {
  # Root account administrative access to the key
  statement {
    sid     = "EnableRootAccountFullAccess"
    effect  = "Allow"
    actions = ["kms:*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.account_id}:root"]
    }
    resources = ["*"]
  }

  # Allow SNS service to use the key for encrypt/decrypt on behalf of publishers/subscribers
  statement {
    sid    = "AllowSNSServiceUseOfKey"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*",
      "kms:Encrypt",
      "kms:DescribeKey"
    ]
    principals {
      type        = "Service"
      identifiers = ["sns.amazonaws.com"]
    }
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }

  # Allow designated publisher roles to use the key
  statement {
    sid    = "AllowPublisherRolesUseOfKey"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*",
      "kms:Encrypt",
      "kms:DescribeKey"
    ]
    principals {
      type        = "AWS"
      identifiers = var.allowed_publisher_role_arns
    }
    resources = ["*"]
  }
}

###############################################
# cloudwatch_logs.tf - Delivery status logging
###############################################
resource "aws_cloudwatch_log_group" "sns_success_logs" {
  name              = "/sns/redwood-billing-alerts/success"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.sns_billing_alerts.arn

  tags = var.tags
}

resource "aws_cloudwatch_log_group" "sns_failure_logs" {
  name              = "/sns/redwood-billing-alerts/failure"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.sns_billing_alerts.arn

  tags = var.tags
}

resource "aws_iam_role" "sns_logging_role" {
  name = "redwood-sns-billing-alerts-logging-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "sns.amazonaws.com"
        }
        Action = "sts:AssumeRole"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = var.account_id
          }
        }
      }
    ]
  })

  tags = var.tags
}

resource "aws_iam_role_policy" "sns_logging_policy" {
  name = "redwood-sns-billing-alerts-logging-policy"
  role = aws_iam_role.sns_logging_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = [
          "${aws_cloudwatch_log_group.sns_success_logs.arn}:*",
          "${aws_cloudwatch_log_group.sns_failure_logs.arn}:*"
        ]
      }
    ]
  })
}

###############################################
# sns.tf - The SNS Topic itself
###############################################
resource "aws_sns_topic" "billing_alerts" {
  name = "redwood-critical-billing-alerts"

  # Encrypt at rest with our CMK
  kms_master_key_id = aws_kms_key.sns_billing_alerts.key_id

  # Delivery status logging - captures success/failure of deliveries
  sqs_success_feedback_role_arn    = aws_iam_role.sns_logging_role.arn
  sqs_failure_feedback_role_arn    = aws_iam_role.sns_logging_role.arn
  sqs_success_feedback_sample_rate = 100

  http_success_feedback_role_arn    = aws_iam_role.sns_logging_role.arn
  http_failure_feedback_role_arn    = aws_iam_role.sns_logging_role.arn
  http_success_feedback_sample_rate = 100

  lambda_success_feedback_role_arn    = aws_iam_role.sns_logging_role.arn
  lambda_failure_feedback_role_arn    = aws_iam_role.sns_logging_role.arn
  lambda_success_feedback_sample_rate = 100

  application_success_feedback_role_arn    = aws_iam_role.sns_logging_role.arn
  application_failure_feedback_role_arn    = aws_iam_role.sns_logging_role.arn
  application_success_feedback_sample_rate = 100

  tags = merge(var.tags, {
    Name       = "redwood-critical-billing-alerts"
    Criticality = "high"
  })
}

###############################################
# sns_policy.tf - Restrictive topic access policy
###############################################
data "aws_iam_policy_document" "topic_policy" {
  # Deny all traffic that is not over TLS
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["SNS:Publish", "SNS:Subscribe", "SNS:Receive"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    resources = [aws_sns_topic.billing_alerts.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Deny publish/subscribe from outside the AWS account, except explicitly allowed roles
  statement {
    sid     = "AllowAccountOwnerFullAccess"
    effect  = "Allow"
    actions = ["SNS:*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.account_id}:root"]
    }
    resources = [aws_sns_topic.billing_alerts.arn]
  }

  # Explicitly scope publish permission to the billing service role(s)
  statement {
    sid     = "AllowScopedPublish"
    effect  = "Allow"
    actions = ["SNS:Publish"]
    principals {
      type        = "AWS"
      identifiers = var.allowed_publisher_role_arns
    }
    resources = [aws_sns_topic.billing_alerts.arn]
  }

  # Explicitly deny publish from any principal not in the allow-list (defense in depth)
  statement {
    sid    = "DenyUnauthorizedPublish"
    effect = "Deny"
    actions = ["SNS:Publish"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    resources = [aws_sns_topic.billing_alerts.arn]
    condition {
      test     = "StringNotEquals"
      variable = "aws:PrincipalArn"
      values   = concat(
        var.allowed_publisher_role_arns,
        ["arn:aws:iam::${var.account_id}:root"]
      )
    }
  }
}

resource "aws_sns_topic_policy" "billing_alerts_policy" {
  arn    = aws_sns_topic.billing_alerts.arn
  policy = data.aws_iam_policy_document.topic_policy.json
}

###############################################
# subscriptions.tf - Ops team subscriptions
###############################################
resource "aws_sns_topic_subscription" "ops_email" {
  for_each  = toset(var.ops_team_email_addresses)
  topic_arn = aws_sns_topic.billing_alerts.arn
  protocol  = "email"
  endpoint  = each.value
}

###############################################
# outputs.tf
###############################################
output "sns_topic_arn" {
  description = "ARN of the critical billing alerts SNS topic"
  value       = aws_sns_topic.billing_alerts.arn
}

output "sns_kms_key_arn" {
  description = "ARN of the CMK used to encrypt the SNS topic"
  value       = aws_kms_key.sns_billing_alerts.arn
}
```

## Security Baseline Controls Implemented

| Control | Implementation |
|---|---|
| **Encryption at rest** | Customer-managed KMS key (`aws_kms_key`) with automatic annual rotation enabled, rather than the AWS-managed `alias/aws/sns` key, giving Redwood control over key policy and audit trail |
| **Encryption in transit** | Explicit `Deny` statement in the topic policy blocking any `Publish`/`Subscribe`/`Receive` when `aws:SecureTransport` is `false` |
| **Least privilege access** | Topic policy scopes `Publish` to a named list of publisher role ARNs only; explicit deny statement blocks all other principals as defense-in-depth |
| **No public/wildcard exposure** | No `Principal: "*"` allow statements; only the account root and named roles are granted access |
| **Key access control** | KMS key policy restricts usage to the SNS service (scoped via `aws:SourceAccount` condition) and the same named publisher roles, avoiding overly broad key grants |
| **Auditability** | Delivery status logging enabled for all protocols (HTTP/S, Lambda, SQS, application) to CloudWatch Log Groups, which are themselves encrypted with the same CMK |
| **Log retention** | CloudWatch log groups set to 90-day retention, consistent with typical SOC2/operational audit requirements |
| **IAM role scoping** | The SNS logging role's trust policy is condition-scoped to `aws:SourceAccount` and its permissions policy is scoped to only the two specific log group ARNs it needs |
| **Tagging/traceability** | Consistent tags for ownership, environment, and data classification support cost allocation and security reviews |

## Notes / Follow-ups for the VP

1. **Publisher role ARNs** (`allowed_publisher_role_arns`) must be supplied at plan time — likely the IAM role used by your billing microservice.
2. **Email subscriptions** require manual confirmation by each ops staff member (SNS email protocol limitation); consider migrating to an SQS or Lambda subscriber with a secondary email/Slack fanout if you want confirmation to be centrally managed.
3. Consider adding an **AWS Config rule** (`sns-encrypted-kms`) and **SCP** at the OU level to prevent future SNS topics from being created without encryption, so this baseline is enforced org-wide rather than per-topic.
4. If cross-account access is ever needed (e.g., a monitoring account), add a scoped statement rather than opening the topic broadly — happy to draft that when the requirement is concrete.