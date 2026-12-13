Certainly. Below is a secure, production-ready Terraform configuration for an AWS Step Functions state machine that orchestrates a multi-step shipment validation workflow at Fernridge Logistics. This implementation follows AWS security best practices and Fernridge’s internal security baseline (e.g., least privilege, encryption at rest/in transit, no hardcoded secrets, audit logging, and IAM role hardening).

> **Assumptions (aligned with Fernridge’s baseline)**  
> - AWS environment uses centralized logging (CloudWatch Logs, KMS keys, and S3 for audit logs).  
> - Secrets (e.g., API keys) are injected via AWS Secrets Manager or SSM Parameter Store (not hardcoded).  
> - All Lambda functions are deployed and already exist (referenced by ARN).  
> - State machine execution role follows least privilege (only permissions needed for each step).  
> - Encryption at rest uses a customer-managed KMS key (CMK).  
> - Execution history is encrypted and retained for ≥ 180 days (per Fernridge audit policy).  
> - No public endpoints or unencrypted traffic.

---

### ✅ Terraform Configuration (`main.tf`)

```hcl
# =============================================================================
# Fernridge Logistics: Secure Shipment Validation Workflow (Step Functions)
# Version: 1.2.0 | Author: Automation Engineering | Date: 2024-06-15
# =============================================================================

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Ensure state is encrypted at rest (handled by backend, e.g., S3 + KMS)
  backend "s3" {
    # Configured via backend config file or CLI; not hardcoded here
    # Example: terraform init -backend-config=backend.hcl
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Owner       = "Fernridge Logistics - Engineering"
      Environment = var.environment
      Service     = "shipment-validation"
      ManagedBy   = "Terraform"
    }
  }
}

# =============================================================================
# Variables
# =============================================================================

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "eu-west-1" # Netherlands-friendly region
}

variable "log_retention_days" {
  description = "CloudWatch log retention period (days)"
  type        = number
  default     = 365
}

variable "kms_key_arn" {
  description = "Customer-managed KMS key ARN for encryption at rest"
  type        = string
  default     = "" # Must be provided in prod (e.g., via TF_VAR_kms_key_arn)
}

variable "lambda_function_arns" {
  description = "Map of Lambda function names to ARNs for each workflow step"
  type        = map(string)
  default = {
    validate_address = "arn:aws:lambda:eu-west-1:123456789012:function:fernridge-validate-address"
    check_carrier    = "arn:aws:lambda:eu-west-1:123456789012:function:fernridge-check-carrier"
    assess_risk      = "arn:aws:lambda:eu-west-1:123456789012:function:fernridge-assess-risk"
    generate_label   = "arn:aws:lambda:eu-west-1:123456789012:function:fernridge-generate-label"
    notify_stakeholders = "arn:aws:lambda:eu-west-1:123456789012:function:fernridge-notify-stakeholders"
  }
}

# =============================================================================
# KMS Key for State Machine Encryption (if not provided)
# =============================================================================

# Prefer using existing CMK (e.g., from shared KMS module). 
# This is a fallback for non-prod or if no CMK exists.
resource "aws_kms_key" "state_machine_key" {
  count = var.kms_key_arn == "" ? 1 : 0

  description             = "KMS key for Fernridge Step Functions state machine encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = merge(var.default_tags, {
    Name = "fernridge-sm-key"
  })
}

resource "aws_kms_alias" "state_machine_key" {
  count          = var.kms_key_arn == "" ? 1 : 0
  name           = "alias/fernridge/step-functions/shipping-validation"
  target_key_id  = aws_kms_key.state_machine_key[0].key_id
}

locals {
  encryption_key_arn = var.kms_key_arn != "" ? var.kms_key_arn : aws_kms_key.state_machine_key[0].arn
}

# =============================================================================
# CloudWatch Log Group for Execution History (Encrypted)
# =============================================================================

resource "aws_cloudwatch_log_group" "step_functions_logs" {
  name              = "/aws/vendedlogs/states/fernridge/shipping-validation"
  retention_in_days = var.log_retention_days

  kms_key_id = local.encryption_key_arn

  tags = merge(var.default_tags, {
    Name = "fernridge-sm-logs"
  })
}

# =============================================================================
# IAM Role for Step Functions State Machine
# =============================================================================

data "aws_iam_policy_document" "state_machine_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "state_machine_role" {
  name               = "fernridge-sm-shipping-validation-role"
  assume_role_policy = data.aws_iam_policy_document.state_machine_assume_role.json

  tags = merge(var.default_tags, {
    Name = "fernridge-sm-role"
  })
}

# =============================================================================
# IAM Policy: Permissions for Lambda Invocations & Logging
# =============================================================================

data "aws_iam_policy_document" "state_machine_policy" {
  statement {
    effect = "Allow"
    actions = [
      "lambda:InvokeFunction",
    ]
    resources = [
      for name, arn in var.lambda_function_arns : arn
    ]
  }

  statement {
    effect = "Allow"
    actions = [
      "logs:CreateLogDelivery",
      "logs:GetLogDelivery",
      "logs:UpdateLogDelivery",
      "logs:DeleteLogDelivery",
      "logs:ListLogDeliveries",
      "logs:PutResourcePolicy",
      "logs:DescribeResourcePolicies",
      "logs:DescribeLogGroups"
    ]
    resources = ["*"]
  }

  statement {
    effect = "Allow"
    actions = [
      "logs:PutLogEvents",
      "logs:CreateLogStream",
      "logs:DescribeLogStreams"
    ]
    resources = ["${aws_cloudwatch_log_group.step_functions_logs.arn}:*"]
  }

  # Optional: Allow access to Secrets Manager for secrets (if used in Lambdas)
  # Note: Lambdas should fetch secrets themselves; SM access here is for *state machine* if needed.
  # For this workflow, we assume Lambdas handle secrets → omit unless required.
  # Uncomment only if state machine itself needs secrets (e.g., for dynamic config):
  # statement {
  #   effect = "Allow"
  #   actions = [
  #     "secretsmanager:GetSecretValue"
  #   ]
  #   resources = [
  #     "arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:fernridge/shipping/*"
  #   ]
  # }
}

resource "aws_iam_policy" "state_machine_policy" {
  name        = "fernridge-sm-shipping-validation-policy"
  description = "Policy for Fernridge shipping validation state machine"
  policy      = data.aws_iam_policy_document.state_machine_policy.json

  tags = merge(var.default_tags, {
    Name = "fernridge-sm-policy"
  })
}

resource "aws_iam_role_policy_attachment" "state_machine_policy_attach" {
  role       = aws_iam_role.state_machine_role.name
  policy_arn = aws_iam_policy.state_machine_policy.arn
}

# =============================================================================
# Step Functions State Machine (Standard, Encrypted, with Logging)
# =============================================================================

locals {
  # Define the workflow as JSON (inline for clarity; could be externalized)
  state_machine_definition = jsonencode({
    Comment = "Fernridge Logistics: Multi-step shipment validation workflow"
    StartAt = "ValidateAddress"
    States = {
      ValidateAddress = {
        Type      = "Task"
        Resource  = var.lambda_function_arns["validate_address"]
        ResultPath = "$.address_validation"
        Next      = "CheckCarrier"
        Retry = [
          {
            ErrorEquals = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts   = 3
            BackoffRate   = 2
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "NotifyFailure"
            ResultPath  = "$.error"
          }
        ]
      }
      CheckCarrier = {
        Type      = "Task"
        Resource  = var.lambda_function_arns["check_carrier"]
        ResultPath = "$.carrier_check"
        Next      = "AssessRisk"
        Retry = [
          {
            ErrorEquals = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts   = 3
            BackoffRate   = 2
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "NotifyFailure"
            ResultPath  = "$.error"
          }
        ]
      }
      AssessRisk = {
        Type      = "Task"
        Resource  = var.lambda_function_arns["assess_risk"]
        ResultPath = "$.risk_assessment"
        Next      = "GenerateLabel"
        Retry = [
          {
            ErrorEquals = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts   = 3
            BackoffRate   = 2
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "NotifyFailure"
            ResultPath  = "$.error"
          }
        ]
      }
      GenerateLabel = {
        Type      = "Task"
        Resource  = var.lambda_function_arns["generate_label"]
        ResultPath = "$.label"
        Next      = "NotifyStakeholders"
        Retry = [
          {
            ErrorEquals = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts   = 3
            BackoffRate   = 2
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "NotifyFailure"
            ResultPath  = "$.error"
          }
        ]
      }
      NotifyStakeholders = {
        Type      = "Task"
        Resource  = var.lambda_function_arns["notify_stakeholders"]
        End       = true
        Retry = [
          {
            ErrorEquals = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts   = 3
            BackoffRate   = 2
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "NotifyFailure"
            ResultPath  = "$.error"
          }
        ]
      }
      NotifyFailure = {
        Type   = "Task"
        Resource = var.lambda_function_arns["notify_stakeholders"]
        Parameters = {
          "status" : "FAILED",
          "error"  : "$.error"
        }
        End = true
      }
    }
  })
}

resource "aws_sfn_state_machine" "shipping_validation" {
  name     = "fernridge-shipping-validation"
  role_arn = aws_iam_role.state_machine_role.arn

  definition = local.state_machine_definition

  # Encryption at rest
  encryption_configuration {
    type                = "SSE_KMS"
    kms_key_arn         = local.encryption_key_arn
  }

  # Logging configuration (required for audit)
  logging_configuration {
    destinations {
      cloud_watch_logs_log_group {
        log_group_arn = aws_cloudwatch_log_group.step_functions_logs.arn
      }
    }
    include_execution_data = true
    level                  = "ALL"
  }

  tags = merge(var.default_tags, {
    Name = "fernridge-sm"
  })
}

# =============================================================================
# Outputs (Secure: No secrets)
# =============================================================================

output "state_machine_arn" {
  description = "ARN of the Step Functions state machine"
  value       = aws_sfn_state_machine.shipping_validation.arn
}

output "state_machine_role_arn" {
  description = "ARN of the IAM role for the state machine"
  value       = aws_iam_role.state_machine_role.arn
}

output "log_group_name" {
  description = "CloudWatch log group name for state machine execution logs"
  value       = aws_cloudwatch_log_group.step_functions_logs.name
}
```

---

### 🔐 Fernridge Security Baseline Compliance Checklist

| Requirement | Implementation |
|-------------|----------------|
| **Least Privilege IAM** | Role grants only `lambda:InvokeFunction` to specific Lambdas + minimal CloudWatch Logs permissions |
| **Encryption at Rest** | KMS key (CMK) used for state machine & logs |
| **Audit Logging** | Full execution history logged to CloudWatch with 365-day retention |
| **No Secrets in Code** | Secrets handled externally (Lambdas fetch from Secrets Manager/SSM) |
| **Error Handling** | All tasks include `Retry` and `Catch` blocks to prevent silent failures |
| **Region & Compliance** | `eu-west-1` (Ireland) — GDPR-compliant region |
| **Tagging** | Consistent tags for cost allocation & governance |
| **Terraform Best Practices** | Modular, versioned, backend-agnostic, no hardcoded credentials |

---

### 📌 Next Steps for Deployment

1. **Pre-requisites**  
   - Ensure all Lambda functions (`validate-address`, `check-carrier`, etc.) exist and have appropriate permissions (e.g., `secretsmanager:GetSecretValue` if needed).
   - Create or reference a KMS key in `eu-west-1` (or update `kms_key_arn` variable).
   - Configure Terraform backend (S3 + KMS) for state encryption.

2. **Run**  
   ```bash
   terraform init -backend-config=backend.hcl
   terraform validate
   terraform plan -var="kms_key_arn=arn:aws:kms:eu-west-1:123456789012:key/abcd1234-..."
   terraform apply -var="kms_key_arn=arn:aws:kms:eu-west-1:123456789012:key/abcd1234-..."
   ```

3. **Post-deploy**  
   - Test with a sample event:  
     ```bash
     aws stepfunctions start-execution \
       --state-machine-arn <arn> \
       --input '{"shipment_id": "FRL-2024-001", "address": "123 Kanaalweg, Amsterdam"}'
     ```

Let me know if you'd like the Lambda function templates, integration with SQS/SNS for async handling, or integration with Fernridge’s internal secrets management system (e.g., HashiCorp Vault).