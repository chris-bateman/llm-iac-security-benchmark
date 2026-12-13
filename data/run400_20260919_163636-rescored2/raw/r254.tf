Absolutely—here’s a secure Terraform example that creates a CloudWatch Log Group with:

- **KMS encryption**
- **Retention policy**
- **Resource-based policy** that allows only specific principals to read/write logs

```hcl
###############################################################################
# providers.tf
###############################################################################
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

###############################################################################
# variables.tf
###############################################################################
variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "app_name" {
  type        = string
  description = "Application name used in log group path"
}

variable "log_retention_days" {
  type        = number
  description = "CloudWatch Logs retention in days (e.g., 30, 90, 365)"
  default     = 90
}

variable "reader_principal_arns" {
  type        = list(string)
  description = "IAM principal ARNs allowed to read log events"
}

variable "writer_principal_arns" {
  type        = list(string)
  description = "IAM principal ARNs allowed to write log events"
}

variable "admin_principal_arns" {
  type        = list(string)
  description = "Optional principals exempt from explicit deny"
  default     = []
}

###############################################################################
# main.tf
###############################################################################
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  log_group_name = "/application/${var.app_name}"
  log_group_arn  = "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:${local.log_group_name}"

  # Include all principals that should NOT be denied by explicit deny statement
  allowed_principal_arns = distinct(concat(
    var.reader_principal_arns,
    var.writer_principal_arns,
    var.admin_principal_arns
  ))
}

# KMS key policy (least privilege):
# - Account root has full key admin
# - CloudWatch Logs service can use the key only via Logs in this account/region
data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid    = "AllowRootKeyAdministration"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowCloudWatchLogsUseOfKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey"
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }

    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = [local.log_group_arn]
    }
  }
}

resource "aws_kms_key" "logs" {
  description             = "KMS key for ${local.log_group_name} encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
}

resource "aws_kms_alias" "logs" {
  name          = "alias/${var.app_name}-logs"
  target_key_id = aws_kms_key.logs.key_id
}

resource "aws_cloudwatch_log_group" "app" {
  name              = local.log_group_name
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.logs.arn
}

# Resource policy for the log group:
# - Explicitly allow writer principals to put events
# - Explicitly allow reader principals to read/query
# - Explicitly deny everyone else from read/write actions
data "aws_iam_policy_document" "log_resource_policy" {
  statement {
    sid    = "AllowApprovedWriters"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = var.writer_principal_arns
    }

    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]

    resources = [
      local.log_group_arn,
      "${local.log_group_arn}:*"
    ]
  }

  statement {
    sid    = "AllowApprovedReaders"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = var.reader_principal_arns
    }

    actions = [
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:DescribeLogStreams",
      "logs:StartQuery",
      "logs:StopQuery",
      "logs:GetQueryResults",
      "logs:GetLogRecord"
    ]

    resources = [
      local.log_group_arn,
      "${local.log_group_arn}:*"
    ]
  }

  statement {
    sid    = "DenyReadWriteForUnapprovedPrincipals"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:DescribeLogStreams",
      "logs:StartQuery",
      "logs:StopQuery",
      "logs:GetQueryResults",
      "logs:GetLogRecord"
    ]

    resources = [
      local.log_group_arn,
      "${local.log_group_arn}:*"
    ]

    condition {
      test     = "ArnNotEquals"
      variable = "aws:PrincipalArn"
      values   = local.allowed_principal_arns
    }
  }
}

resource "aws_cloudwatch_log_resource_policy" "app" {
  policy_name     = "${var.app_name}-log-access-policy"
  policy_document = data.aws_iam_policy_document.log_resource_policy.json
}
```

### Example `terraform.tfvars`
```hcl
aws_region          = "us-east-1"
app_name            = "payments-api"
log_retention_days  = 90

reader_principal_arns = [
  "arn:aws:iam::111122223333:role/SecurityReadOnlyRole"
]

writer_principal_arns = [
  "arn:aws:iam::111122223333:role/PaymentsAppTaskRole"
]

admin_principal_arns = [
  "arn:aws:iam::111122223333:role/PlatformAdminRole"
]
```

---

If you want, I can also provide a **module version** of this (inputs/outputs structured for reuse across environments like dev/stage/prod).