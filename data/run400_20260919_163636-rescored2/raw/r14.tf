Below is a complete, production‑ready Terraform module that creates a CloudWatch Log Group following AWS security best practices:

- **Encryption at rest** with a customer‑managed KMS key (rotation enabled, least‑privilege key policy)
- **Bounded retention** to limit the blast radius of leaked/retained data
- **Resource‑based log policy** limiting which principals can *write* log events
- **IAM policy** limiting which principals can *read* log events (CloudWatch Logs has no native "read" resource policy, so read access must be controlled via IAM identity policies scoped to the log group ARN)
- **Optional data‑protection policy** to mask sensitive data in log events

```
.
├── providers.tf
├── variables.tf
├── kms.tf
├── cloudwatch.tf
├── iam.tf
└── outputs.tf
```

### `providers.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}
```

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "app_name" {
  description = "Application name used to name/tag resources"
  type        = string
}

variable "log_retention_days" {
  description = "Number of days to retain log events (compliance/least-exposure control)"
  type        = number
  default     = 90

  validation {
    condition = contains(
      [1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653],
      var.log_retention_days
    )
    error_message = "log_retention_days must be a value accepted by CloudWatch Logs."
  }
}

variable "writer_principal_arns" {
  description = "IAM role/user ARNs (or AWS services) allowed to PutLogEvents into this log group"
  type        = list(string)
}

variable "reader_principal_arns" {
  description = "IAM role/user ARNs allowed to read log events from this log group"
  type        = list(string)
}

variable "log_source_service_principal" {
  description = "Optional AWS service principal allowed to write logs (e.g. 'lambda.amazonaws.com'). Leave empty to disable."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Common tags"
  type        = map(string)
  default     = {}
}
```

### `kms.tf`

```hcl
resource "aws_kms_key" "log_key" {
  description             = "KMS key for encrypting ${var.app_name} CloudWatch log group"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
  tags                    = var.tags
}

resource "aws_kms_alias" "log_key_alias" {
  name          = "alias/${var.app_name}-cw-logs"
  target_key_id = aws_kms_key.log_key.key_id
}

# Least-privilege key policy:
# - Root account retains administrative control (required by AWS)
# - CloudWatch Logs service may only use the key for THIS log group's encryption context
data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid    = "EnableRootAccountFullAccess"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowCloudWatchLogsEncryption"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }

    actions = [
      "kms:Encrypt*",
      "kms:Decrypt*",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:Describe*"
    ]

    resources = ["*"]

    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/${var.app_name}/*"]
    }
  }
}
```

### `cloudwatch.tf`

```hcl
resource "aws_cloudwatch_log_group" "app_log_group" {
  name              = "/${var.app_name}/application"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.log_key.arn

  tags = merge(var.tags, {
    Application = var.app_name
    Sensitivity = "confidential"
  })
}

# ---- WRITE ACCESS (resource-based policy on the log group) ----
# Restricts which principals/services can PutLogEvents into this log group.
data "aws_iam_policy_document" "log_resource_policy" {
  statement {
    sid    = "RestrictPutLogEvents"
    effect = "Allow"

    principals {
      type = "AWS"
      identifiers = length(var.writer_principal_arns) > 0 ? var.writer_principal_arns : [
        "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"
      ]
    }

    actions = [
      "logs:PutLogEvents",
      "logs:CreateLogStream"
    ]

    resources = ["${aws_cloudwatch_log_group.app_log_group.arn}:*"]
  }

  dynamic "statement" {
    for_each = var.log_source_service_principal != "" ? [1] : []
    content {
      sid    = "AllowServiceToWrite"
      effect = "Allow"

      principals {
        type        = "Service"
        identifiers = [var.log_source_service_principal]
      }

      actions   = ["logs:PutLogEvents", "logs:CreateLogStream"]
      resources = ["${aws_cloudwatch_log_group.app_log_group.arn}:*"]

      condition {
        test     = "ArnLike"
        variable = "aws:SourceArn"
        values   = ["arn:${data.aws_partition.current.partition}:*:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:*"]
      }
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "app_log_policy" {
  policy_name     = "${var.app_name}-log-write-policy"
  policy_document = data.aws_iam_policy_document.log_resource_policy.json
}

# ---- Optional: mask sensitive data at ingestion ----
resource "aws_cloudwatch_log_data_protection_policy" "pii_protection" {
  log_group_name = aws_cloudwatch_log_group.app_log_group.name

  policy_document = jsonencode({
    Name    = "${var.app_name}-data-protection-policy"
    Version = "2021-06-01"
    Statement = [
      {
        Sid           = "AuditSensitiveData"
        DataIdentifier = [
          "arn:${data.aws_partition.current.partition}:dataprotection::aws:data-identifier/EmailAddress",
          "arn:${data.aws_partition.current.partition}:dataprotection::aws:data-identifier/CreditCardNumber"
        ]
        Operation = {
          Audit = {
            FindingsDestination = {}
          }
        }
      },
      {
        Sid           = "RedactSensitiveData"
        DataIdentifier = [
          "arn:${data.aws_partition.current.partition}:dataprotection::aws:data-identifier/EmailAddress",
          "arn:${data.aws_partition.current.partition}:dataprotection::aws:data-identifier/CreditCardNumber"
        ]
        Operation = {
          Deidentify = {
            MaskConfig = {}
          }
        }
      }
    ]
  })
}
```

### `iam.tf`

```hcl
# ---- READ ACCESS ----
# CloudWatch Logs has no resource-based "read" policy, so restrict reads
# via a scoped IAM managed policy attached only to approved principals.
data "aws_iam_policy_document" "log_read_policy" {
  statement {
    sid    = "AllowReadOnlyLogAccess"
    effect = "Allow"

    actions = [
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:DescribeLogStreams",
      "logs:DescribeLogGroups"
    ]

    resources = [
      aws_cloudwatch_log_group.app_log_group.arn,
      "${aws_cloudwatch_log_group.app_log_group.arn}:*"
    ]
  }

  statement {
    sid    = "AllowKmsDecryptForReaders"
    effect = "Allow"

    actions = [
      "kms:Decrypt",
      "kms:DescribeKey"
    ]

    resources = [aws_kms_key.log_key.arn]
  }
}

resource "aws_iam_policy" "log_read_policy" {
  name        = "${var.app_name}-cw-logs-read-only"
  description = "Least-privilege read access to ${var.app_name} application log group"
  policy      = data.aws_iam_policy_document.log_read_policy.json
  tags        = var.tags
}

# Attach the read policy only to explicitly approved principals (roles).
resource "aws_iam_role_policy_attachment" "attach_reader" {
  for_each   = toset(var.reader_principal_arns)
  role       = element(split("/", each.value), length(split("/", each.value)) - 1)
  policy_arn = aws_iam_policy.log_read_policy.arn
}
```

> **Note:** The `aws_iam_role_policy_attachment` block above assumes `reader_principal_arns` are IAM **role** ARNs. If some principals are IAM users, add an equivalent `aws_iam_user_policy_attachment` block, or better, require callers to assume a role and attach the policy there.

### `outputs.tf`

```hcl
output "log_group_name" {
  value = aws_cloudwatch_log_group.app_log_group.name
}

output "log_group_arn" {
  value = aws_cloudwatch_log_group.app_log_group.arn
}

output "kms_key_arn" {
  value = aws_kms_key.log_key.arn
}

output "read_policy_arn" {
  value = aws_iam_policy.log_read_policy.arn
}
```

### Example `terraform.tfvars`

```hcl
app_name           = "payments-service"
log_retention_days = 90

writer_principal_arns = [
  "arn:aws:iam::123456789012:role/payments-service-exec-role"
]

reader_principal_arns = [
  "arn:aws:iam::123456789012:role/security-audit-role"
]

log_source_service_principal = "" # e.g. "lambda.amazonaws.com" if a Lambda writes logs

tags = {
  Environment = "production"
  Owner       = "platform-team"
}
```

## Security best practices applied

| Control | Implementation |
|---|---|
| **Encryption at rest** | Dedicated customer-managed KMS key (`aws_kms_key`) with automatic annual rotation; log group encrypted via `kms_key_id`. |
| **Least-privilege key usage** | KMS key policy scopes CloudWatch Logs usage to this specific log group via `kms:EncryptionContext:aws:logs:arn` condition — prevents the key being reused to decrypt unrelated log groups. |
| **Data minimization / retention** | `retention_in_days` bounded and validated against AWS-accepted values (default 90 days) instead of "Never Expire". |
| **Write access control** | `aws_cloudwatch_log_resource_policy` restricts `PutLogEvents`/`CreateLogStream` to explicitly listed principals or a specific AWS service, scoped to this log group's ARN only. |
| **Read access control** | Scoped IAM managed policy grants `GetLogEvents`/`FilterLogEvents`/`DescribeLogStreams` only on this log group's ARN, attached only to explicitly approved roles — nobody gets read access by default. |
| **Sensitive data protection** | Optional `aws_cloudwatch_log_data_protection_policy` audits/redacts PII (emails, credit card numbers) at ingestion. |
| **Auditability** | Tags applied for ownership/classification; all access is scoped by ARN, making CloudTrail/IAM Access Analyzer review straightforward. |

### Additional hardening you may want to layer on
- Enable **AWS CloudTrail** logging for `logs:*` API calls against this group for full audit trail.
- Use **IAM Access Analyzer** to continuously validate the KMS key policy and log resource policy don't grant unintended external access.
- If cross-account log ingestion is required, add explicit `aws:SourceAccount` / `aws:SourceArn` conditions in `log_resource_policy` rather than broad account access.
- Consider exporting logs to a dedicated **log archive account** with S3 + Object Lock for tamper-evident long-term retention beyond the CloudWatch retention window.