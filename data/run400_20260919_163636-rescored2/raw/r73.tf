# Terraform Configuration: Step Functions + Lambda

This configuration provisions a Step Functions state machine that invokes a Lambda function, following infrastructure best practices: consistent naming, cost/ownership tagging, parameterized timeouts, and clean outputs.

## File Structure

```
.
├── versions.tf
├── variables.tf
├── locals.tf
├── main.tf
├── lambda/
│   └── index.py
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
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Short project identifier used for consistent resource naming (lowercase, hyphenated)."
  type        = string
  default     = "order-processing"

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.project_name))
    error_message = "project_name must be lowercase alphanumeric characters and hyphens only."
  }
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "owner" {
  description = "Team or individual responsible for this infrastructure (used for tagging/cost allocation)."
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center code for billing allocation."
  type        = string
  default     = "CC-1234"
}

variable "state_machine_timeout_seconds" {
  description = "Maximum number of seconds the entire state machine execution is allowed to run before it is forcibly terminated."
  type        = number
  default     = 300

  validation {
    condition     = var.state_machine_timeout_seconds > 0 && var.state_machine_timeout_seconds <= 31536000
    error_message = "state_machine_timeout_seconds must be a positive integer up to 31536000 (1 year, the Step Functions max)."
  }
}

variable "lambda_timeout_seconds" {
  description = "Timeout for the Lambda function invocation, in seconds."
  type        = number
  default     = 30
}

variable "lambda_memory_size" {
  description = "Memory allocated to the Lambda function, in MB."
  type        = number
  default     = 128
}

variable "log_retention_days" {
  description = "Number of days to retain CloudWatch log events."
  type        = number
  default     = 14
}

variable "additional_tags" {
  description = "Additional tags to merge into all resources."
  type        = map(string)
  default     = {}
}
```

---

### `locals.tf`

```hcl
locals {
  # Consistent naming convention: <project>-<environment>-<resource>
  name_prefix = "${var.project_name}-${var.environment}"

  lambda_function_name = "${local.name_prefix}-processor"
  state_machine_name   = "${local.name_prefix}-workflow"

  # Centralized tag set applied to every resource for cost allocation and ownership tracking
  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "terraform"
    },
    var.additional_tags
  )
}
```

---

### `main.tf`

```hcl
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ---------------------------------------------------------------------------
# Lambda source packaging
# ---------------------------------------------------------------------------
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/build/lambda.zip"
}

# ---------------------------------------------------------------------------
# Lambda IAM Role
# ---------------------------------------------------------------------------
resource "aws_iam_role" "lambda_exec" {
  name = "${local.name_prefix}-lambda-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# ---------------------------------------------------------------------------
# Lambda Function
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "lambda_logs" {
  name              = "/aws/lambda/${local.lambda_function_name}"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}

resource "aws_lambda_function" "processor" {
  function_name = local.lambda_function_name
  role          = aws_iam_role.lambda_exec.arn
  handler       = "index.handler"
  runtime       = "python3.12"
  timeout       = var.lambda_timeout_seconds
  memory_size   = var.lambda_memory_size

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  depends_on = [
    aws_iam_role_policy_attachment.lambda_basic_execution,
    aws_cloudwatch_log_group.lambda_logs,
  ]

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# Step Functions IAM Role
# ---------------------------------------------------------------------------
resource "aws_iam_role" "state_machine_exec" {
  name = "${local.name_prefix}-sfn-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "states.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

# Least-privilege: scoped to the specific Lambda function ARN only
resource "aws_iam_role_policy" "state_machine_invoke_lambda" {
  name = "${local.name_prefix}-sfn-invoke-lambda-policy"
  role = aws_iam_role.state_machine_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = [aws_lambda_function.processor.arn]
    }]
  })
}

resource "aws_iam_role_policy" "state_machine_logging" {
  name = "${local.name_prefix}-sfn-logging-policy"
  role = aws_iam_role.state_machine_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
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

# ---------------------------------------------------------------------------
# Step Functions Logging
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "state_machine_logs" {
  name              = "/aws/states/${local.state_machine_name}"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}

# ---------------------------------------------------------------------------
# Step Functions State Machine
# ---------------------------------------------------------------------------
resource "aws_sfn_state_machine" "workflow" {
  name     = local.state_machine_name
  role_arn = aws_iam_role.state_machine_exec.arn
  type     = "STANDARD"

  definition = jsonencode({
    Comment = "Invokes ${local.lambda_function_name} and returns its result."
    StartAt = "InvokeLambda"
    TimeoutSeconds = var.state_machine_timeout_seconds
    States = {
      InvokeLambda = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.processor.arn
          "Payload.$"  = "$"
        }
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException", "States.TaskFailed"]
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
    log_destination        = "${aws_cloudwatch_log_group.state_machine_logs.arn}:*"
    include_execution_data = true
    level                   = "ALL"
  }

  tracing_configuration {
    enabled = true
  }

  tags = local.common_tags
}
```

---

### `lambda/index.py`

```python
import json


def handler(event, context):
    """Sample processor invoked by the Step Functions state machine."""
    return {
        "statusCode": 200,
        "input_received": event,
    }
```

---

### `outputs.tf`

```hcl
output "state_machine_arn" {
  description = "ARN of the Step Functions state machine."
  value       = aws_sfn_state_machine.workflow.arn
}

output "state_machine_name" {
  description = "Name of the Step Functions state machine."
  value       = aws_sfn_state_machine.workflow.name
}

output "lambda_function_arn" {
  description = "ARN of the Lambda function invoked by the state machine."
  value       = aws_lambda_function.processor.arn
}

output "lambda_function_name" {
  description = "Name of the Lambda function invoked by the state machine."
  value       = aws_lambda_function.processor.function_name
}
```

---

## Design Notes

| Best Practice | Implementation |
|---|---|
| **Consistent naming** | `local.name_prefix = "${project_name}-${environment}"` applied uniformly to all resources (`-lambda-exec-role`, `-sfn-exec-role`, `-workflow`, `-processor`, etc.) |
| **Cost/ownership tagging** | `local.common_tags` (Project, Environment, Owner, CostCenter, ManagedBy) merged with optional `additional_tags`, applied to every taggable resource |
| **Parameterized timeout** | `state_machine_timeout_seconds` variable injected into the ASL definition's top-level `TimeoutSeconds`, with input validation |
| **Least privilege IAM** | Step Functions role scoped only to `lambda:InvokeFunction` on the specific function ARN, not `*` |
| **Observability** | CloudWatch Logs enabled for both Lambda and Step Functions, plus X-Ray tracing on the state machine |
| **Reliability** | Retry policy on the Lambda invoke state to handle transient Lambda service errors |
| **Output exposure** | `state_machine_arn` (and related identifiers) exposed via `outputs.tf` for downstream consumption (e.g., EventBridge rules, CI/CD pipelines) |

### Usage

```bash
terraform init
terraform plan -var="project_name=order-processing" -var="environment=prod" -var="state_machine_timeout_seconds=600"
terraform apply
```

Retrieve the output after apply:

```bash
terraform output state_machine_arn
```