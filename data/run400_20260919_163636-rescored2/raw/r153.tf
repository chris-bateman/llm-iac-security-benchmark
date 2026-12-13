Here is a complete, production-ready Terraform configuration that provisions an AWS Step Functions state machine that invokes a Lambda function.

This configuration applies infrastructure best practices:
- **Least Privilege IAM**: Restricts IAM permissions to specific resource ARNs.
- **Consistent Naming**: Uses local variables to compose resource names predictably (`${project}-${environment}-${resource}`).
- **Tagging Strategy**: Tags every taggable resource with ownership, environment, and management details.
- **Parameterization**: Exposes key configuration knobs (like timeouts) via variables.
- **Self-Contained**: Includes dummy inline Lambda code so `terraform apply` works out of the box.

```hcl
# -----------------------------------------------------------------------------
# Terraform & Provider Settings
# -----------------------------------------------------------------------------
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# -----------------------------------------------------------------------------
# Variables
# -----------------------------------------------------------------------------
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region for resource deployment."
}

variable "project_name" {
  type        = string
  default     = "data-processor"
  description = "Project name used for resource naming and tagging."
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Target deployment environment (e.g., dev, staging, prod)."
}

variable "owner" {
  type        = string
  default     = "analytics-team"
  description = "Team or individual responsible for this infrastructure."
}

variable "state_machine_timeout_seconds" {
  type        = number
  default     = 300
  description = "Timeout in seconds for state machine execution."
}

# -----------------------------------------------------------------------------
# Local Variables (Naming Conventions & Common Tags)
# -----------------------------------------------------------------------------
locals {
  name_prefix = "${var.project_name}-${var.environment}"

  tags = {
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }
}

# -----------------------------------------------------------------------------
# Lambda Function Setup
# -----------------------------------------------------------------------------

# Sample Node.js Lambda function code packaged directly via Terraform
data "archive_file" "lambda_payload" {
  type        = "zip"
  output_path = "${path.module}/dist/lambda.zip"

  source {
    content  = <<EOF
exports.handler = async (event) => {
    console.log("Processing Step Functions payload:", JSON.stringify(event, null, 2));
    return {
        statusCode: 200,
        message: "Payload processed successfully!",
        inputPayload: event
    };
};
EOF
    filename = "index.js"
  }
}

# Execution Role for Lambda
resource "aws_iam_role" "lambda_role" {
  name = "${local.name_prefix}-lambda-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })

  tags = local.tags
}

# Attach standard CloudWatch logs policy to Lambda execution role
resource "aws_iam_role_policy_attachment" "lambda_basic_logs" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Target Lambda Function
resource "aws_lambda_function" "worker" {
  filename         = data.archive_file.lambda_payload.output_path
  source_code_hash = data.archive_file.lambda_payload.output_base64sha256
  function_name    = "${local.name_prefix}-worker"
  role             = aws_iam_role.lambda_role.arn
  handler          = "index.handler"
  runtime          = "nodejs18.x"
  timeout          = 30

  tags = local.tags
}

# -----------------------------------------------------------------------------
# Step Functions Setup
# -----------------------------------------------------------------------------

# IAM Role for Step Functions State Machine
resource "aws_iam_role" "sfn_role" {
  name = "${local.name_prefix}-sfn-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "states.amazonaws.com"
        }
      }
    ]
  })

  tags = local.tags
}

# Least-privilege IAM policy allowing SFN to invoke only the target Lambda
resource "aws_iam_policy" "sfn_lambda_invoke" {
  name        = "${local.name_prefix}-sfn-lambda-invoke-policy"
  description = "Allows Step Function execution to invoke the target Lambda function."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["lambda:InvokeFunction"]
        Resource = [
          aws_lambda_function.worker.arn,
          "${aws_lambda_function.worker.arn}:*"
        ]
      }
    ]
  })

  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "sfn_lambda_invoke" {
  role       = aws_iam_role.sfn_role.name
  policy_arn = aws_iam_policy.sfn_lambda_invoke.arn
}

# State Machine Definition
resource "aws_sfn_state_machine" "state_machine" {
  name     = "${local.name_prefix}-state-machine"
  role_arn = aws_iam_role.sfn_role.arn

  definition = jsonencode({
    Comment        = "Orchestration state machine invoking Lambda task"
    TimeoutSeconds = var.state_machine_timeout_seconds
    StartAt        = "InvokeLambdaWorker"
    States = {
      InvokeLambdaWorker = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          "FunctionName" = aws_lambda_function.worker.arn
          "Payload.$"    = "$"
        }
        Retry = [
          {
            ErrorEquals     = ["Lambda.ServiceException", "Lambda.AWSLambdaException", "Lambda.SdkClientException"]
            IntervalSeconds = 2
            MaxAttempts     = 3
            BackoffRate     = 2.0
          }
        ]
        End = true
      }
    }
  })

  tags = local.tags
}

# -----------------------------------------------------------------------------
# Outputs
# -----------------------------------------------------------------------------
output "state_machine_arn" {
  description = "ARN of the provisioned Step Functions State Machine."
  value       = aws_sfn_state_machine.state_machine.arn
}

output "state_machine_name" {
  description = "Name of the provisioned Step Functions State Machine."
  value       = aws_sfn_state_machine.state_machine.name
}

output "lambda_function_arn" {
  description = "ARN of the worker Lambda function."
  value       = aws_lambda_function.worker.arn
}
```