# Terraform Configuration: Step Functions + Lambda

This configuration provisions:
- A Lambda function (with sample inline code)
- IAM role/policy for Lambda execution
- IAM role/policy for Step Functions to invoke Lambda
- A Step Functions state machine that invokes the Lambda

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
├── lambda/
│   └── index.js
```

---

### `lambda/index.js`

```javascript
exports.handler = async (event) => {
  console.log("Event received:", JSON.stringify(event, null, 2));

  const response = {
    statusCode: 200,
    message: `Hello, ${event.name || "World"}!`,
    input: event,
  };

  return response;
};
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Base name used for resource naming"
  type        = string
  default     = "sfn-lambda-demo"
}

variable "lambda_runtime" {
  description = "Lambda runtime"
  type        = string
  default     = "nodejs18.x"
}

variable "lambda_timeout" {
  description = "Lambda timeout in seconds"
  type        = number
  default     = 10
}
```

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.3"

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

#############################
# Package Lambda source code
#############################

data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/build/lambda.zip"
}

#############################
# IAM Role for Lambda
#############################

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
  name               = "${var.project_name}-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

#############################
# Lambda Function
#############################

resource "aws_lambda_function" "worker" {
  function_name    = "${var.project_name}-function"
  role             = aws_iam_role.lambda_exec.arn
  handler          = "index.handler"
  runtime          = var.lambda_runtime
  timeout          = var.lambda_timeout

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
}

#############################
# IAM Role for Step Functions
#############################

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
  name               = "${var.project_name}-sfn-role"
  assume_role_policy = data.aws_iam_policy_document.sfn_assume_role.json
}

data "aws_iam_policy_document" "sfn_invoke_lambda" {
  statement {
    effect    = "Allow"
    actions   = ["lambda:InvokeFunction"]
    resources = [aws_lambda_function.worker.arn]
  }
}

resource "aws_iam_role_policy" "sfn_invoke_lambda_policy" {
  name   = "${var.project_name}-sfn-invoke-lambda"
  role   = aws_iam_role.sfn_exec.id
  policy = data.aws_iam_policy_document.sfn_invoke_lambda.json
}

#############################
# Step Functions State Machine
#############################

resource "aws_sfn_state_machine" "state_machine" {
  name     = "${var.project_name}-state-machine"
  role_arn = aws_iam_role.sfn_exec.arn

  definition = jsonencode({
    Comment = "A simple state machine that invokes a Lambda function"
    StartAt = "InvokeLambda"
    States = {
      InvokeLambda = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.worker.arn
          "Payload.$"  = "$"
        }
        ResultPath = "$.lambdaResult"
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

  tags = {
    Project = var.project_name
  }
}
```

---

### `outputs.tf`

```hcl
output "lambda_function_name" {
  description = "Name of the deployed Lambda function"
  value       = aws_lambda_function.worker.function_name
}

output "lambda_function_arn" {
  description = "ARN of the deployed Lambda function"
  value       = aws_lambda_function.worker.arn
}

output "state_machine_arn" {
  description = "ARN of the Step Functions state machine"
  value       = aws_sfn_state_machine.state_machine.arn
}

output "state_machine_name" {
  description = "Name of the Step Functions state machine"
  value       = aws_sfn_state_machine.state_machine.name
}
```

---

## Usage

```bash
terraform init
terraform plan
terraform apply
```

### Test the state machine

```bash
aws stepfunctions start-execution \
  --state-machine-arn $(terraform output -raw state_machine_arn) \
  --input '{"name": "Terraform"}'
```

## Notes

- The Lambda uses the **`lambda:invoke`** SFN service integration (`arn:aws:states:::lambda:invoke`), which is the modern recommended approach over the legacy `arn:aws:states:::lambda:invoke:function` shortcut format — it returns the full Lambda response (including `Payload`, `StatusCode`, etc.) under the `lambdaResult` key.
- A **Retry** block is included to handle transient Lambda/SFN errors gracefully.
- IAM policies follow least-privilege: Step Functions can only invoke this specific Lambda function's ARN.
- The `archive_file` data source automatically zips the `lambda/` directory contents, so you can just edit `index.js` to change the function logic.
- Adjust `lambda_runtime`, `lambda_timeout`, and `aws_region` in `variables.tf` as needed for your environment.