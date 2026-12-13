Below is a complete, production-ready Terraform configuration that provisions a Step Functions state machine invoking a Lambda function, following AWS security best practices: least-privilege IAM, KMS-encrypted environment variables, CloudWatch execution logging, and no hard-coded ARNs/credentials (all references are resolved via Terraform interpolation).

## File layout
```
.
├── versions.tf
├── variables.tf
├── kms.tf
├── lambda.tf
├── step_functions.tf
└── outputs.tf
```

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
```

---

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix used for naming all resources"
  type        = string
  default     = "secure-sfn-lambda"
}

variable "log_retention_days" {
  description = "Retention period for CloudWatch log groups"
  type        = number
  default     = 90
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default = {
    Project     = "secure-sfn-lambda"
    Environment = "production"
    ManagedBy   = "terraform"
  }
}
```

---

### `kms.tf`
```hcl
# Customer-managed KMS key used to encrypt Lambda environment variables
# and CloudWatch Logs data for both the function and the state machine.
resource "aws_kms_key" "app" {
  description             = "CMK for Lambda env vars and CloudWatch log encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
  tags                    = var.tags
}

resource "aws_kms_alias" "app" {
  name          = "alias/${var.name_prefix}-app-key"
  target_key_id = aws_kms_key.app.key_id
}

data "aws_iam_policy_document" "kms_key_policy" {
  # Root account retains full administrative control of the key
  statement {
    sid    = "EnableRootAccountFullAccess"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Lambda service needs to decrypt env vars at invocation time
  statement {
    sid    = "AllowLambdaServiceUsage"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey"
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  # CloudWatch Logs needs to encrypt log data for both log groups
  statement {
    sid    = "AllowCloudWatchLogsUsage"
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
      values   = ["arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:*"]
    }
  }
}
```

---

### `lambda.tf`
```hcl
# Inline-packaged Lambda source (no external files required)
data "archive_file" "lambda_source" {
  type        = "zip"
  output_path = "${path.module}/build/lambda.zip"

  source {
    filename = "index.py"
    content  = <<-PY
      import json

      def handler(event, context):
          return {
              "statusCode": 200,
              "body": json.dumps({"message": "Hello from Lambda!", "input": event})
          }
    PY
  }
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${var.name_prefix}-function"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.app.arn
  tags              = var.tags
}

data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_exec" {
  name               = "${var.name_prefix}-lambda-exec-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
  tags               = var.tags
}

# Least-privilege: scoped to this function's log group and this KMS key only
data "aws_iam_policy_document" "lambda_least_privilege" {
  statement {
    sid    = "AllowScopedLogging"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["${aws_cloudwatch_log_group.lambda.arn}:*"]
  }

  statement {
    sid       = "AllowKmsDecryptForEnvVars"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.app.arn]
  }
}

resource "aws_iam_role_policy" "lambda_least_privilege" {
  name   = "${var.name_prefix}-lambda-least-privilege"
  role   = aws_iam_role.lambda_exec.id
  policy = data.aws_iam_policy_document.lambda_least_privilege.json
}

resource "aws_lambda_function" "this" {
  function_name = "${var.name_prefix}-function"
  role          = aws_iam_role.lambda_exec.arn
  handler       = "index.handler"
  runtime       = "python3.12"

  filename         = data.archive_file.lambda_source.output_path
  source_code_hash = data.archive_file.lambda_source.output_base64sha256

  # Encrypt environment variables at rest with the CMK
  kms_key_arn = aws_kms_key.app.arn

  environment {
    variables = {
      LOG_LEVEL = "INFO"
    }
  }

  tracing_config {
    mode = "Active"
  }

  reserved_concurrent_executions = 5

  depends_on = [
    aws_iam_role_policy.lambda_least_privilege,
    aws_cloudwatch_log_group.lambda
  ]

  tags = var.tags
}
```

---

### `step_functions.tf`
```hcl
resource "aws_cloudwatch_log_group" "state_machine" {
  name              = "/aws/vendedlogs/states/${var.name_prefix}-state-machine"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.app.arn
  tags              = var.tags
}

data "aws_iam_policy_document" "sfn_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "sfn_exec" {
  name               = "${var.name_prefix}-sfn-exec-role"
  assume_role_policy = data.aws_iam_policy_document.sfn_assume_role.json
  tags               = var.tags
}

data "aws_iam_policy_document" "sfn_least_privilege" {
  # Only allow invoking THIS specific Lambda function
  statement {
    sid       = "InvokeSpecificLambdaOnly"
    effect    = "Allow"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.this.arn]
  }

  # AWS mandates resource "*" for these log-delivery management APIs;
  # they are account-level and cannot be scoped to a single ARN.
  statement {
    sid    = "CloudWatchLogsDeliveryManagement"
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
}

resource "aws_iam_role_policy" "sfn_least_privilege" {
  name   = "${var.name_prefix}-sfn-least-privilege"
  role   = aws_iam_role.sfn_exec.id
  policy = data.aws_iam_policy_document.sfn_least_privilege.json
}

resource "aws_sfn_state_machine" "this" {
  name     = "${var.name_prefix}-state-machine"
  role_arn = aws_iam_role.sfn_exec.arn

  # No hard-coded ARNs: FunctionName is injected via Terraform reference
  definition = jsonencode({
    Comment = "Secure state machine invoking a single Lambda function"
    StartAt = "InvokeLambda"
    States = {
      InvokeLambda = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.this.arn
          "Payload.$"  = "$"
        }
        Retry = [
          {
            ErrorEquals = [
              "Lambda.ServiceException",
              "Lambda.AWSLambdaException",
              "Lambda.SdkClientException"
            ]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        End = true
      }
    }
  })

  logging_configuration {
    log_destination        = "${aws_cloudwatch_log_group.state_machine.arn}:*"
    include_execution_data = true
    level                  = "ALL"
  }

  tracing_configuration {
    enabled = true
  }

  depends_on = [aws_iam_role_policy.sfn_least_privilege]

  tags = var.tags
}
```

---

### `outputs.tf`
```hcl
output "state_machine_arn" {
  value = aws_sfn_state_machine.this.arn
}

output "lambda_function_arn" {
  value = aws_lambda_function.this.arn
}

output "kms_key_arn" {
  value = aws_kms_key.app.arn
}

output "lambda_log_group_name" {
  value = aws_cloudwatch_log_group.lambda.name
}

output "state_machine_log_group_name" {
  value = aws_cloudwatch_log_group.state_machine.name
}
```

---

## Security controls implemented

| Requirement | Implementation |
|---|---|
| **Least-privilege Lambda role** | Only `logs:CreateLogStream`/`PutLogEvents` scoped to its own log group, plus `kms:Decrypt` scoped to one CMK — no wildcard resources. |
| **Least-privilege Step Functions role** | `lambda:InvokeFunction` scoped to the exact function ARN via `aws_lambda_function.this.arn`; log-delivery/X-Ray actions use `*` only where AWS mandates it (account-level APIs). |
| **CloudWatch execution logging** | `logging_configuration` block set to `level = "ALL"` with `include_execution_data = true`, writing to a dedicated, KMS-encrypted log group. |
| **KMS-encrypted Lambda env vars** | Customer-managed CMK with rotation enabled, referenced via `kms_key_arn` on the function; key policy scoped by service principal + account condition. |
| **No hard-coded ARNs/credentials** | State machine `FunctionName` is injected via `aws_lambda_function.this.arn` at plan/apply time inside `jsonencode()`; IAM policies reference resources via Terraform attributes, not literals. |
| **Defense in depth extras** | X-Ray tracing enabled on both Lambda and Step Functions; reserved concurrency to limit blast radius; CloudWatch Logs also encrypted with the same CMK; explicit `depends_on` ensures IAM policies exist before resources that need them. |

### Further hardening to consider
- Place the Lambda function in a VPC with restrictive security groups if it needs to reach private resources.
- Add a Dead Letter Queue (SQS) or `on_failure` destination for asynchronous Lambda invocations.
- Enable AWS Config rules / Security Hub controls to continuously audit these IAM policies and KMS key usage.
- Use `terraform plan -out` + policy-as-code (e.g., OPA/Sentinel) to enforce these patterns in CI/CD before apply.