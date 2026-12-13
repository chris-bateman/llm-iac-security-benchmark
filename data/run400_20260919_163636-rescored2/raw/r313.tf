Great request — here’s a clean, production-friendly Terraform example that provisions:

- a Lambda function,
- a Step Functions state machine that invokes that Lambda,
- consistent naming,
- useful cost/ownership tags,
- a parameterized state machine timeout,
- and an output exposing the state machine ARN.

You can split this into `versions.tf`, `variables.tf`, `main.tf`, and `outputs.tf`.

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = ">= 2.4"
    }
  }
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

variable "project" {
  description = "Project or application name (used for naming/tagging)."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g., dev, test, prod)."
  type        = string
}

variable "owner" {
  description = "Owner/team responsible for the resources."
  type        = string
}

variable "cost_center" {
  description = "Cost center code for chargeback/showback tagging."
  type        = string
}

variable "state_machine_timeout_seconds" {
  description = "Maximum runtime for the Step Functions state machine execution in seconds."
  type        = number
  default     = 300

  validation {
    condition     = var.state_machine_timeout_seconds > 0
    error_message = "state_machine_timeout_seconds must be greater than 0."
  }
}

variable "lambda_runtime" {
  description = "Runtime for the Lambda function."
  type        = string
  default     = "python3.11"
}

variable "lambda_timeout_seconds" {
  description = "Lambda function timeout in seconds."
  type        = number
  default     = 30
}

variable "log_retention_days" {
  description = "CloudWatch log retention period for Lambda logs."
  type        = number
  default     = 14
}

variable "additional_tags" {
  description = "Additional tags to apply to all taggable resources."
  type        = map(string)
  default     = {}
}
```

---

### `main.tf`
```hcl
provider "aws" {
  region = var.aws_region
}

locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
    },
    var.additional_tags
  )
}

# -------------------------
# Lambda package (inline)
# -------------------------
data "archive_file" "lambda_zip" {
  type        = "zip"
  output_path = "${path.module}/lambda.zip"

  source {
    filename = "index.py"
    content  = <<-PYTHON
      import json

      def handler(event, context):
          return {
              "statusCode": 200,
              "body": json.dumps({
                  "message": "Hello from Lambda",
                  "input": event
              })
          }
    PYTHON
  }
}

# -------------------------
# IAM for Lambda
# -------------------------
resource "aws_iam_role" "lambda_execution" {
  name = "${local.name_prefix}-lambda-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "lambda_basic_logging" {
  role       = aws_iam_role.lambda_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Optional explicit log group to control retention
resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.name_prefix}-handler"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}

# -------------------------
# Lambda function
# -------------------------
resource "aws_lambda_function" "handler" {
  function_name    = "${local.name_prefix}-handler"
  role             = aws_iam_role.lambda_execution.arn
  runtime          = var.lambda_runtime
  handler          = "index.handler"
  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  timeout          = var.lambda_timeout_seconds

  tags = local.common_tags

  depends_on = [
    aws_iam_role_policy_attachment.lambda_basic_logging,
    aws_cloudwatch_log_group.lambda
  ]
}

# -------------------------
# IAM for Step Functions
# -------------------------
resource "aws_iam_role" "sfn_execution" {
  name = "${local.name_prefix}-sfn-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "states.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy" "sfn_invoke_lambda" {
  name = "${local.name_prefix}-sfn-invoke-lambda"
  role = aws_iam_role.sfn_execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "AllowInvokeLambda"
      Effect = "Allow"
      Action = [
        "lambda:InvokeFunction"
      ]
      Resource = [
        aws_lambda_function.handler.arn
      ]
    }]
  })
}

# -------------------------
# Step Functions state machine
# -------------------------
resource "aws_sfn_state_machine" "this" {
  name     = "${local.name_prefix}-state-machine"
  role_arn = aws_iam_role.sfn_execution.arn
  type     = "STANDARD"

  definition = jsonencode({
    Comment        = "State machine that invokes a Lambda function"
    StartAt        = "InvokeLambda"
    TimeoutSeconds = var.state_machine_timeout_seconds
    States = {
      InvokeLambda = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.handler.arn
          Payload = {
            "executionId.$" = "$$.Execution.Id"
            "input.$"       = "$"
          }
        }
        OutputPath = "$.Payload"
        End        = true
      }
    }
  })

  tags = local.common_tags
}
```

---

### `outputs.tf`
```hcl
output "state_machine_arn" {
  description = "ARN of the Step Functions state machine."
  value       = aws_sfn_state_machine.this.arn
}
```

---

If you want, I can also provide:
1) a `terraform.tfvars` example, and  
2) a version that uses an existing Lambda artifact (S3 or local zip) instead of inline code.