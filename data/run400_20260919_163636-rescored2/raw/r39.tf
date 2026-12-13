# Fernridge Logistics – Shipment Validation Step Functions Workflow

Below is a production-ready Terraform configuration implementing a secure Step Functions state machine that orchestrates a multi-step shipment validation workflow, invoking Lambda functions at each stage, aligned with a typical internal security baseline (least-privilege IAM, encryption at rest/in transit, logging, tracing, no wildcard permissions).

## Architecture

```
Start → ValidateShipmentData → CheckInventory → ValidateCustoms → ConfirmCarrier → NotifyCompletion → End
              (on failure at any step → HandleValidationFailure → Fail)
```

---

## `variables.tf`

```hcl
variable "project_name" {
  description = "Project/application name used for resource naming"
  type        = string
  default     = "fernridge-shipment-validation"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "production"
}

variable "kms_key_arn" {
  description = "KMS CMK ARN used to encrypt logs, state machine data and Lambda env vars"
  type        = string
}

variable "lambda_functions" {
  description = "Map of Lambda function ARNs for each validation stage"
  type = object({
    validate_shipment_data = string
    check_inventory         = string
    validate_customs        = string
    confirm_carrier         = string
    notify_completion       = string
    handle_failure          = string
  })
}

variable "log_retention_days" {
  description = "CloudWatch log retention period in days"
  type        = number
  default     = 90
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default = {
    Company     = "FernridgeLogistics"
    Application = "ShipmentValidation"
    ManagedBy   = "Terraform"
  }
}
```

---

## `logging.tf`

```hcl
resource "aws_cloudwatch_log_group" "state_machine" {
  name              = "/aws/vendedlogs/states/${var.project_name}-${var.environment}"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = var.tags
}
```

---

## `iam.tf`

```hcl
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# --- Trust policy: only Step Functions may assume this role ---
data "aws_iam_policy_document" "sfn_assume_role" {
  statement {
    sid     = "AllowStepFunctionsAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }

    # Prevent confused-deputy: scope to this account
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "state_machine" {
  name               = "${var.project_name}-${var.environment}-sfn-role"
  assume_role_policy = data.aws_iam_policy_document.sfn_assume_role.json
  tags               = var.tags
}

# --- Least-privilege: only the specific Lambda ARNs may be invoked ---
data "aws_iam_policy_document" "sfn_lambda_invoke" {
  statement {
    sid    = "InvokeSpecificLambdasOnly"
    effect = "Allow"
    actions = [
      "lambda:InvokeFunction"
    ]
    resources = [
      var.lambda_functions.validate_shipment_data,
      var.lambda_functions.check_inventory,
      var.lambda_functions.validate_customs,
      var.lambda_functions.confirm_carrier,
      var.lambda_functions.notify_completion,
      var.lambda_functions.handle_failure,
    ]
  }
}

resource "aws_iam_policy" "sfn_lambda_invoke" {
  name   = "${var.project_name}-${var.environment}-sfn-lambda-invoke"
  policy = data.aws_iam_policy_document.sfn_lambda_invoke.json
}

resource "aws_iam_role_policy_attachment" "sfn_lambda_invoke" {
  role       = aws_iam_role.state_machine.name
  policy_arn = aws_iam_policy.sfn_lambda_invoke.arn
}

# --- Logging permissions (required for CloudWatch Logs integration) ---
data "aws_iam_policy_document" "sfn_logging" {
  statement {
    sid    = "CloudWatchLogsDelivery"
    effect = "Allow"
    actions = [
      "logs:CreateLogDelivery",
      "logs:GetLogDelivery",
      "logs:UpdateLogDelivery",
      "logs:DeleteLogDelivery",
      "logs:ListLogDeliveries",
      "logs:PutResourcePolicy",
      "logs:DescribeResourcePolicies",
      "logs:DescribeLogGroups",
    ]
    resources = ["*"] # AWS requires * for these log-delivery control-plane actions
  }
}

resource "aws_iam_policy" "sfn_logging" {
  name   = "${var.project_name}-${var.environment}-sfn-logging"
  policy = data.aws_iam_policy_document.sfn_logging.json
}

resource "aws_iam_role_policy_attachment" "sfn_logging" {
  role       = aws_iam_role.state_machine.name
  policy_arn = aws_iam_policy.sfn_logging.arn
}

# --- X-Ray tracing (least privilege, no resource-level restriction possible) ---
data "aws_iam_policy_document" "sfn_xray" {
  statement {
    sid    = "XRayTracing"
    effect = "Allow"
    actions = [
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords",
      "xray:GetSamplingRules",
      "xray:GetSamplingTargets",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "sfn_xray" {
  name   = "${var.project_name}-${var.environment}-sfn-xray"
  policy = data.aws_iam_policy_document.sfn_xray.json
}

resource "aws_iam_role_policy_attachment" "sfn_xray" {
  role       = aws_iam_role.state_machine.name
  policy_arn = aws_iam_policy.sfn_xray.arn
}
```

---

## `state_machine.tf`

```hcl
resource "aws_sfn_state_machine" "shipment_validation" {
  name     = "${var.project_name}-${var.environment}"
  role_arn = aws_iam_role.state_machine.arn
  type     = "STANDARD"

  # Encrypt state machine definition/data at rest with customer-managed KMS key
  encryption_configuration {
    type                             = "CUSTOMER_MANAGED_KMS_KEY"
    kms_key_id                       = var.kms_key_arn
    kms_data_key_reuse_period_seconds = 60
  }

  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.state_machine.arn}:*"
    include_execution_data = true
    level                  = "ALL"
  }

  tracing_configuration {
    enabled = true
  }

  definition = jsonencode({
    Comment = "Fernridge Logistics - Multi-step shipment validation workflow"
    StartAt = "ValidateShipmentData"
    States = {

      ValidateShipmentData = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_functions.validate_shipment_data
          "Payload.$"  = "$"
        }
        ResultPath   = "$.validationResult"
        TimeoutSeconds = 30
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException", "States.Timeout"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            ResultPath  = "$.error"
            Next        = "HandleValidationFailure"
          }
        ]
        Next = "CheckInventory"
      }

      CheckInventory = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_functions.check_inventory
          "Payload.$"  = "$"
        }
        ResultPath     = "$.inventoryResult"
        TimeoutSeconds = 30
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException", "States.Timeout"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            ResultPath  = "$.error"
            Next        = "HandleValidationFailure"
          }
        ]
        Next = "ValidateCustoms"
      }

      ValidateCustoms = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_functions.validate_customs
          "Payload.$"  = "$"
        }
        ResultPath     = "$.customsResult"
        TimeoutSeconds = 30
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException", "States.Timeout"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            ResultPath  = "$.error"
            Next        = "HandleValidationFailure"
          }
        ]
        Next = "ConfirmCarrier"
      }

      ConfirmCarrier = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_functions.confirm_carrier
          "Payload.$"  = "$"
        }
        ResultPath     = "$.carrierResult"
        TimeoutSeconds = 30
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException", "States.Timeout"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            ResultPath  = "$.error"
            Next        = "HandleValidationFailure"
          }
        ]
        Next = "NotifyCompletion"
      }

      NotifyCompletion = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_functions.notify_completion
          "Payload.$"  = "$"
        }
        ResultPath     = "$.notificationResult"
        TimeoutSeconds = 30
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException", "States.Timeout"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            ResultPath  = "$.error"
            Next        = "HandleValidationFailure"
          }
        ]
        End = true
      }

      HandleValidationFailure = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_functions.handle_failure
          "Payload.$"  = "$"
        }
        ResultPath     = "$.failureHandling"
        TimeoutSeconds = 30
        Next           = "ShipmentValidationFailed"
      }

      ShipmentValidationFailed = {
        Type  = "Fail"
        Error = "ShipmentValidationFailed"
        Cause = "One or more validation stages failed. See failureHandling output for details."
      }
    }
  })

  tags = var.tags

  depends_on = [
    aws_iam_role_policy_attachment.sfn_lambda_invoke,
    aws_iam_role_policy_attachment.sfn_logging,
    aws_iam_role_policy_attachment.sfn_xray,
  ]
}
```

---

## `outputs.tf`

```hcl
output "state_machine_arn" {
  description = "ARN of the shipment validation Step Functions state machine"
  value       = aws_sfn_state_machine.shipment_validation.arn
}

output "state_machine_role_arn" {
  description = "IAM role ARN used by the state machine"
  value       = aws_iam_role.state_machine.arn
}

output "state_machine_log_group" {
  description = "CloudWatch log group capturing execution history"
  value       = aws_cloudwatch_log_group.state_machine.name
}
```

---

## Security baseline controls addressed

| Control | Implementation |
|---|---|
| **Least-privilege IAM** | `lambda:InvokeFunction` scoped to explicit function ARNs only; separate policies per capability instead of one broad policy |
| **Confused-deputy protection** | `aws:SourceAccount` condition on the assume-role trust policy |
| **Encryption at rest** | Customer-managed KMS key (`CUSTOMER_MANAGED_KMS_KEY`) on the state machine, and KMS-encrypted CloudWatch log group |
| **Encryption in transit** | All AWS API calls (Step Functions, Lambda, Logs) use TLS by default |
| **Full audit logging** | `logging_configuration` set to `level = "ALL"` with execution data captured, sent to a dedicated log group |
| **Observability** | X-Ray `tracing_configuration` enabled for distributed tracing across Lambda invocations |
| **Resilience** | `Retry` blocks with exponential backoff on transient Lambda/service errors at every stage |
| **Fail-safe error handling** | `Catch` blocks routing all unhandled errors to a dedicated `HandleValidationFailure` Lambda and terminal `Fail` state, avoiding silent failures |
| **No wildcard resources** | Wildcards used only where AWS mandates them (log-delivery control-plane, X-Ray) — never for Lambda invocation |
| **Timeouts** | Explicit `TimeoutSeconds` per task to prevent hung executions |
| **Tagging/traceability** | Consistent tags for cost allocation and ownership tracking |

### Notes / prerequisites
1. `var.kms_key_arn` must reference a CMK whose key policy grants `states.amazonaws.com` and `logs.<region>.amazonaws.com` the necessary `kms:Decrypt`/`kms:GenerateDataKey` permissions — add this to your KMS key policy resource.
2. Lambda function resource policies must separately allow invocation from `states.amazonaws.com` if not already covered by the IAM role permissions (standard for `lambda:InvokeFunction`).
3. Consider enabling **AWS Config** or **Security Hub** rules to continuously verify this state machine remains encrypted and logged, per Fernridge's baseline drift-detection requirements.