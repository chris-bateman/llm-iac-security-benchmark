```hcl
###############################################################################
# Terraform: Secure AWS Step Functions workflow for shipment validation
# Fernridge Logistics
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

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name_prefix = "fernridge-shipment-${var.environment}"

  # Keep Lambda list centralized for least-privilege IAM
  lambda_arns = [
    var.lambda_validate_order_arn,
    var.lambda_validate_address_arn,
    var.lambda_validate_compliance_arn,
    var.lambda_finalize_shipment_arn
  ]

  common_tags = merge(
    {
      Project     = "shipment-validation"
      Environment = var.environment
      ManagedBy   = "terraform"
      Company     = "Fernridge Logistics"
    },
    var.tags
  )
}

###############################################################################
# KMS key for Step Functions data encryption + CloudWatch Logs encryption
###############################################################################

data "aws_iam_policy_document" "kms_policy" {
  statement {
    sid    = "AllowAccountAdministration"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow Step Functions service to use the key for this account/region
  statement {
    sid    = "AllowStepFunctionsUse"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }

    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey",
      "kms:DescribeKey"
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:states:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:stateMachine:${local.name_prefix}*"]
    }
  }

  # Allow CloudWatch Logs service encryption for this account/region
  statement {
    sid    = "AllowCloudWatchLogsUse"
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
      "kms:Describe*"
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_kms_key" "workflow" {
  description             = "KMS CMK for Fernridge shipment Step Functions and logs"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_policy.json
  tags                    = local.common_tags
}

resource "aws_kms_alias" "workflow" {
  name          = "alias/${local.name_prefix}-workflow"
  target_key_id = aws_kms_key.workflow.key_id
}

###############################################################################
# CloudWatch Log Group (encrypted + retention)
###############################################################################

resource "aws_cloudwatch_log_group" "sfn" {
  name              = "/aws/vendedlogs/states/${local.name_prefix}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.workflow.arn
  tags              = local.common_tags
}

###############################################################################
# IAM Role for Step Functions (hardened trust + least privilege)
###############################################################################

data "aws_iam_policy_document" "sfn_assume_role" {
  statement {
    sid     = "StepFunctionsAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:states:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:stateMachine:${local.name_prefix}*"]
    }
  }
}

resource "aws_iam_role" "sfn" {
  name               = "${local.name_prefix}-sfn-role"
  assume_role_policy = data.aws_iam_policy_document.sfn_assume_role.json
  tags               = local.common_tags
}

data "aws_iam_policy_document" "sfn_permissions" {
  # Invoke only the workflow Lambdas
  statement {
    sid    = "InvokeWorkflowLambdas"
    effect = "Allow"
    actions = [
      "lambda:InvokeFunction"
    ]
    resources = local.lambda_arns
  }

  # Required for Step Functions -> CloudWatch Logs integration
  # (AWS currently requires some * scope actions here)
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
      "logs:DescribeLogGroups"
    ]
    resources = ["*"]
  }

  # X-Ray tracing support
  statement {
    sid    = "XRayTracing"
    effect = "Allow"
    actions = [
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords",
      "xray:GetSamplingRules",
      "xray:GetSamplingTargets"
    ]
    resources = ["*"]
  }

  # KMS usage constrained via service path
  statement {
    sid    = "UseKmsForWorkflowAndLogs"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey",
      "kms:DescribeKey"
    ]
    resources = [aws_kms_key.workflow.arn]

    condition {
      test     = "ForAnyValue:StringLike"
      variable = "kms:ViaService"
      values = [
        "states.${data.aws_region.current.name}.amazonaws.com",
        "logs.${data.aws_region.current.name}.amazonaws.com"
      ]
    }
  }
}

resource "aws_iam_role_policy" "sfn" {
  name   = "${local.name_prefix}-sfn-inline"
  role   = aws_iam_role.sfn.id
  policy = data.aws_iam_policy_document.sfn_permissions.json
}

###############################################################################
# Step Functions State Machine
###############################################################################

resource "aws_sfn_state_machine" "shipment_validation" {
  name     = "${local.name_prefix}-workflow"
  role_arn = aws_iam_role.sfn.arn
  type     = "STANDARD"

  # Encrypt state machine data at rest
  encryption_configuration {
    type                              = "KMS"
    kms_key_id                        = aws_kms_key.workflow.arn
    kms_data_key_reuse_period_seconds = 300
  }

  # Secure logging (do not include full execution data to reduce sensitive exposure)
  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.sfn.arn}:*"
    include_execution_data = false
    level                  = "ERROR"
  }

  tracing_configuration {
    enabled = true
  }

  definition = jsonencode({
    Comment = "Fernridge shipment validation workflow"
    StartAt = "ValidateOrder"
    States = {
      ValidateOrder = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_validate_order_arn
          Payload.$    = "$"
        }
        ResultPath = "$.validateOrder"
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "WorkflowFailed"
          }
        ]
        Next = "ValidateAddress"
      }

      ValidateAddress = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_validate_address_arn
          Payload.$    = "$"
        }
        ResultPath = "$.validateAddress"
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "WorkflowFailed"
          }
        ]
        Next = "ValidateCompliance"
      }

      ValidateCompliance = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_validate_compliance_arn
          Payload.$    = "$"
        }
        ResultPath = "$.validateCompliance"
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "WorkflowFailed"
          }
        ]
        Next = "FinalizeShipment"
      }

      FinalizeShipment = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = var.lambda_finalize_shipment_arn
          Payload.$    = "$"
        }
        ResultPath = "$.finalizeShipment"
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts     = 2
            BackoffRate     = 2.0
          }
        ]
        Catch = [
          {
            ErrorEquals = ["States.ALL"]
            Next        = "WorkflowFailed"
          }
        ]
        Next = "WorkflowSucceeded"
      }

      WorkflowSucceeded = {
        Type = "Succeed"
      }

      WorkflowFailed = {
        Type  = "Fail"
        Error = "ShipmentValidationFailed"
        Cause = "A validation step failed."
      }
    }
  })

  tags = local.common_tags
}
```

```hcl
###############################################################################
# variables.tf
###############################################################################

variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "environment" {
  type        = string
  description = "Environment name (e.g., dev, test, prod)"
}

variable "log_retention_days" {
  type        = number
  description = "CloudWatch log retention in days"
  default     = 90
}

variable "lambda_validate_order_arn" {
  type        = string
  description = "ARN of Lambda that validates order integrity"
}

variable "lambda_validate_address_arn" {
  type        = string
  description = "ARN of Lambda that validates shipment address"
}

variable "lambda_validate_compliance_arn" {
  type        = string
  description = "ARN of Lambda that validates compliance/security checks"
}

variable "lambda_finalize_shipment_arn" {
  type        = string
  description = "ARN of Lambda that finalizes shipment validation decision"
}

variable "tags" {
  type        = map(string)
  description = "Additional tags"
  default     = {}
}
```

If you want, I can also provide a version that uses **Lambda aliases** (e.g., `:prod`) and enforces invocation only of those aliases for stricter release control.