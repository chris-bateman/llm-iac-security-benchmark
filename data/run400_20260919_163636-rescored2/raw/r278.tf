```hcl
############################################
# main.tf
############################################
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
  # No hard-coded credentials here.
  # Use IAM role, SSO, or environment-based auth.
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  lambda_function_name = "${var.project_name}-processor"
  sfn_name             = "${var.project_name}-workflow"
}

############################################
# KMS key for Lambda environment encryption
############################################
resource "aws_kms_key" "lambda_env" {
  description             = "KMS key for Lambda environment variable encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = var.tags
}

resource "aws_kms_alias" "lambda_env" {
  name          = "alias/${var.project_name}-lambda-env"
  target_key_id = aws_kms_key.lambda_env.key_id
}

############################################
# CloudWatch Log Groups
############################################
resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.lambda_function_name}"
  retention_in_days = 30
  tags              = var.tags
}

resource "aws_cloudwatch_log_group" "sfn" {
  name              = "/aws/vendedlogs/states/${local.sfn_name}"
  retention_in_days = 30
  tags              = var.tags
}

############################################
# Lambda IAM Role (least privilege)
############################################
resource "aws_iam_role" "lambda_exec" {
  name = "${var.project_name}-lambda-exec"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "LambdaAssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

resource "aws_iam_policy" "lambda_logs" {
  name = "${var.project_name}-lambda-logs"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "WriteLambdaLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "${aws_cloudwatch_log_group.lambda.arn}:*"
      }
    ]
  })
}

resource "aws_iam_policy" "lambda_kms" {
  name = "${var.project_name}-lambda-kms"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "UseKmsForEnvVars"
      Effect = "Allow"
      Action = [
        "kms:Decrypt",
        "kms:Encrypt",
        "kms:GenerateDataKey",
        "kms:DescribeKey"
      ]
      Resource = aws_kms_key.lambda_env.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_logs_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_logs.arn
}

resource "aws_iam_role_policy_attachment" "lambda_kms_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_kms.arn
}

############################################
# Lambda Function
############################################
resource "aws_lambda_function" "processor" {
  function_name = local.lambda_function_name
  role          = aws_iam_role.lambda_exec.arn

  filename         = var.lambda_zip_path
  source_code_hash = filebase64sha256(var.lambda_zip_path)

  handler = "index.handler"
  runtime = "python3.12"
  timeout = 10

  kms_key_arn = aws_kms_key.lambda_env.arn

  environment {
    variables = {
      STAGE = var.environment
    }
  }

  depends_on = [aws_cloudwatch_log_group.lambda]
  tags       = var.tags
}

############################################
# Step Functions IAM Role (least privilege)
############################################
resource "aws_iam_role" "sfn_exec" {
  name = "${var.project_name}-sfn-exec"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "StepFunctionsAssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "states.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

# Only allow invoking this specific Lambda
resource "aws_iam_policy" "sfn_invoke_lambda" {
  name = "${var.project_name}-sfn-invoke-lambda"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "InvokeSpecificLambda"
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = [aws_lambda_function.processor.arn]
    }]
  })
}

# Permissions required for Step Functions execution logging
resource "aws_iam_policy" "sfn_logging" {
  name = "${var.project_name}-sfn-logging"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "AllowStepFunctionsLogging"
      Effect = "Allow"
      Action = [
        "logs:CreateLogDelivery",
        "logs:GetLogDelivery",
        "logs:UpdateLogDelivery",
        "logs:DeleteLogDelivery",
        "logs:ListLogDeliveries",
        "logs:PutResourcePolicy",
        "logs:DescribeResourcePolicies",
        "logs:DescribeLogGroups"
      ]
      Resource = "*"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "sfn_invoke_attach" {
  role       = aws_iam_role.sfn_exec.name
  policy_arn = aws_iam_policy.sfn_invoke_lambda.arn
}

resource "aws_iam_role_policy_attachment" "sfn_logging_attach" {
  role       = aws_iam_role.sfn_exec.name
  policy_arn = aws_iam_policy.sfn_logging.arn
}

############################################
# Step Functions State Machine
############################################
resource "aws_sfn_state_machine" "workflow" {
  name     = local.sfn_name
  role_arn = aws_iam_role.sfn_exec.arn
  type     = "STANDARD"

  # No hard-coded ARNs/credentials in definition:
  # Lambda ARN is injected from Terraform resource attribute.
  definition = jsonencode({
    Comment = "Secure workflow invoking Lambda"
    StartAt = "InvokeProcessor"
    States = {
      InvokeProcessor = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.processor.arn
          Payload.$    = "$"
        }
        OutputPath = "$.Payload"
        End        = true
      }
    }
  })

  logging_configuration {
    level                  = "ALL"
    include_execution_data = true
    log_destination        = "${aws_cloudwatch_log_group.sfn.arn}:*"
  }

  tags = var.tags
}
```

```hcl
############################################
# variables.tf
############################################
variable "aws_region" {
  description = "AWS region to deploy resources in"
  type        = string
}

variable "project_name" {
  description = "Prefix/name for resources"
  type        = string
}

variable "environment" {
  description = "Environment label (e.g., dev, prod)"
  type        = string
}

variable "lambda_zip_path" {
  description = "Path to Lambda deployment package zip"
  type        = string
}

variable "tags" {
  description = "Common tags"
  type        = map(string)
  default     = {}
}
```

### Notes on security best practices applied
- **Least privilege IAM**:
  - Lambda role can only write to its own log group and use only the specific KMS key.
  - Step Functions role can only invoke the specific Lambda and has only required logging permissions.
- **State machine execution logging enabled** in CloudWatch Logs.
- **Lambda environment variables encrypted** via a customer-managed KMS key with rotation enabled.
- **No hard-coded ARNs/credentials** in the Step Functions definition; Lambda ARN is dynamically referenced from Terraform state.  

If you want, I can also provide a version that uses `templatefile()` for the ASL JSON definition and includes X-Ray tracing + KMS encryption for CloudWatch log groups too.