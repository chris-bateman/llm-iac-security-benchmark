Here’s a complete Terraform example that creates:

1. A **Lambda function**
2. An **IAM role for Lambda**
3. An **IAM role for Step Functions**
4. A **Step Functions state machine** that invokes the Lambda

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

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

# --------------------------
# Lambda function + IAM role
# --------------------------

resource "aws_iam_role" "lambda_exec_role" {
  name = "tf-lambda-exec-role"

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
}

resource "aws_iam_role_policy_attachment" "lambda_basic_logs" {
  role       = aws_iam_role.lambda_exec_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Package Lambda code directly from Terraform
data "archive_file" "lambda_zip" {
  type        = "zip"
  output_path = "${path.module}/lambda.zip"

  source {
    filename = "index.py"
    content  = <<-PYTHON
def handler(event, context):
    return {
        "statusCode": 200,
        "message": "Hello from Lambda",
        "input": event
    }
PYTHON
  }
}

resource "aws_lambda_function" "hello" {
  function_name    = "tf-stepfn-target-lambda"
  role             = aws_iam_role.lambda_exec_role.arn
  handler          = "index.handler"
  runtime          = "python3.12"
  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
}

# ------------------------------------
# Step Functions role + invoke policy
# ------------------------------------

resource "aws_iam_role" "sfn_role" {
  name = "tf-stepfunctions-role"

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
}

resource "aws_iam_role_policy" "sfn_invoke_lambda" {
  name = "tf-sfn-invoke-lambda-policy"
  role = aws_iam_role.sfn_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = aws_lambda_function.hello.arn
    }]
  })
}

# --------------------------
# Step Functions state machine
# --------------------------

resource "aws_sfn_state_machine" "invoke_lambda_sm" {
  name     = "tf-invoke-lambda-state-machine"
  role_arn = aws_iam_role.sfn_role.arn

  definition = jsonencode({
    Comment = "A state machine that invokes Lambda"
    StartAt = "InvokeLambda"
    States = {
      InvokeLambda = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.hello.arn
          "Payload.$"  = "$"
        }
        OutputPath = "$.Payload"
        End        = true
      }
    }
  })
}

output "state_machine_arn" {
  value = aws_sfn_state_machine.invoke_lambda_sm.arn
}

output "lambda_arn" {
  value = aws_lambda_function.hello.arn
}
```

### Run it

```bash
terraform init
terraform apply
```

If you want, I can also provide a version that uses an **existing Lambda** (only creates Step Functions + IAM), or one that includes a **CloudWatch Logs configuration** for Step Functions executions.