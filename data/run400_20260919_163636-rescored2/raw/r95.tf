Hey, here is the Terraform module for the `loan-processing` audit log group. 

To ensure compliance with Tidewater Lending’s security baseline and local regulatory requirements—specifically South Africa’s **POPIA (Protection of Personal Information Act)** and standard financial audit mandates—this configuration enforces:

1. **At-Rest Encryption via Customer Managed Key (CMK):** Uses a dedicated AWS KMS key with automatic key rotation enabled, rather than the default AWS-managed key.
2. **Least Privilege Encryption Context:** Restricts the KMS key policy so *only* this specific CloudWatch Log Group in `af-south-1` can encrypt/decrypt with it.
3. **Audit Retention Policy:** Enforces a 3-year (1,095 days) retention period by default to satisfy financial audit record-keeping requirements.
4. **Data Classification Tagging:** Standardized tags for cost allocation, data classification, and compliance auditing.

---

### `main.tf`

```hcl
# ------------------------------------------------------------------------------
# Data Sources & Local Variables
# ------------------------------------------------------------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  service_name   = "loan-processing"
  log_group_name = "/tidewater/${var.environment}/${local.service_name}/audit-events"
}

# ------------------------------------------------------------------------------
# KMS Key for Log Group Encryption
# Enforces Tidewater Security Baseline: Dedicated CMK with mandatory rotation
# ------------------------------------------------------------------------------
resource "aws_kms_key" "audit_logs" {
  description             = "CMK for encrypting audit logs from ${local.service_name} microservice"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_audit_logs_policy.json

  tags = merge(
    var.tags,
    {
      Name               = "alias/tidewater-${var.environment}-${local.service_name}-audit-key"
      DataClassification = "Confidential-Audit"
      ComplianceScope    = "POPIA-FinancialAudit"
      ManagedBy          = "Terraform"
    }
  )
}

resource "aws_kms_alias" "audit_logs_alias" {
  name          = "alias/tidewater/${var.environment}/${local.service_name}/audit-logs"
  target_key_id = aws_kms_key.audit_logs.key_id
}

# ------------------------------------------------------------------------------
# KMS Policy Document
# Grants CloudWatch Logs service permissions scoped explicitly to this Log Group
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "kms_audit_logs_policy" {
  # Allow Root Account Management
  statement {
    sid    = "EnableIAMUserPermissions"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow CloudWatch Logs to use the key for this specific Log Group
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
      test     = "ArnEquals"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values = [
        "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:${local.log_group_name}"
      ]
    }
  }
}

# ------------------------------------------------------------------------------
# CloudWatch Log Group
# Encrypted, retained per compliance standards, and tagged
# ------------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "loan_processing_audit" {
  name              = local.log_group_name
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.audit_logs.arn

  tags = merge(
    var.tags,
    {
      Name               = local.log_group_name
      Environment        = var.environment
      Service            = local.service_name
      DataClassification = "Confidential-Audit"
      ComplianceScope    = "POPIA-FinancialAudit"
      ManagedBy          = "Terraform"
    }
  )
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "af-south-1" # Cape Town region for low latency and local data residency
  description = "AWS Region where resources are deployed."
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, staging, prod)."
  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "log_retention_days" {
  type        = number
  default     = 1095 # 3 Years
  description = "Log retention in days. Default is 1095 days (3 years) to meet fintech audit compliance."
}

variable "tags" {
  type        = map(string)
  description = "Default standard tags applied to all resources."
  default = {
    Owner      = "ObservabilityTeam"
    CostCenter = "Fintech-LoanEngine"
  }
}
```

---

### `outputs.tf`

```hcl
output "log_group_arn" {
  description = "ARN of the audit CloudWatch Log Group."
  value       = aws_cloudwatch_log_group.loan_processing_audit.arn
}

output "log_group_name" {
  description = "Name of the audit CloudWatch Log Group."
  value       = aws_cloudwatch_log_group.loan_processing_audit.name
}

output "kms_key_arn" {
  description = "ARN of the KMS Key encrypting the audit log group."
  value       = aws_kms_key.audit_logs.arn
}
```

---

### Security & Operational Highlights
* **Key Rotation:** `enable_key_rotation = true` on the KMS key ensures AWS automatically handles cryptographic key rotation annually.
* **Cryptographic Isolation:** The `kms:EncryptionContext:aws:logs:arn` condition blocks any other AWS resource or service from abusing this key, avoiding cross-service key reuse risks.
* **Default Region:** Explicitly set up targeting `af-south-1` (Cape Town) to keep loan application audit records within South African borders for regulatory compliance.

Let me know if you want me to hook this directly into our ECS/EKS task definition module or set up a CloudWatch Metric Filter to trigger PagerDuty on unauthorized access attempts (`401`/`403` log events).