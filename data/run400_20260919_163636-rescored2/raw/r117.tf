Here is a complete, ready-to-use Terraform configuration. It creates:

1. **A Python Lambda function** (including inline code packaged automatically via Terraform).
2. **IAM Roles and Policies** granting Lambda permission to run and Step Functions permission to invoke the Lambda.
3. **An AWS Step Functions State Machine** that triggers the Lambda function using the optimized AWS SDK integration (`lambda:invoke`).

### Terraform Configuration (`main.tf`)

```hcl
terraform {
  required_version = ">= 1.0.0"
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
  region = "us-east-1" # Change to your preferred region
}

# ==========================================
# 1. LAMBDA FUNCTION RESOURCES
# ==========================================

# Package the Python code into a zip archive on the fly
data "archive_file" "lambda_zip" {
  type        = "zip"
  output_path = "${path.module}/lambda_function.zip"
  source {
    content  = <<EOF
def lambda_handler(event, context):
    print("Received event:", event)
    return {
        'statusCode': 200,
        'message': 'Hello from Lambda invoked by Step Functions!',
        'input_data': event
    }
EOF
    filename = "index.py"
  }
}

# IAM Role for Lambda
resource "aws_iam_role" "lambda_role" {
  name = "demo_sfn_lambda_execution_role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })
}

# Attach basic execution policy (CloudWatch Logs) to Lambda Role
resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# The Lambda Function
resource "aws_lambda_function" "demo_lambda" {
  filename         = data.archive_file.lambda_zip.output_path
  function_name    = "demo_sfn_target_function"
  role             = aws_iam_role.lambda_role.arn
  handler          = "index.lambda_handler"
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  runtime          = "python3.11"
}

# ==========================================
# 2. STEP FUNCTIONS RESOURCES
# ==========================================

# IAM Role for Step Functions
resource "aws_iam_role" "sfn_role" {
  name = "demo_step_function_execution_role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "states.amazonaws.com"
      }
    }]
  })
}

# IAM Policy allowing Step Functions to invoke the Lambda function
resource "aws_iam_policy" "sfn_lambda_policy" {
  name        = "demo_sfn_invoke_lambda_policy"
  description = "Allows Step Functions to invoke the target Lambda function"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = [
        aws_lambda_function.demo_lambda.arn,
        "${aws_lambda_function.demo_lambda.arn}:*"
      ]
    }]
  })
}

# Attach the policy to the Step Functions Role
resource "aws_iam_role_policy_attachment" "sfn_attach_policy" {
  role       = aws_iam_role.sfn_role.name
  policy_arn = aws_iam_policy.sfn_lambda_policy.arn
}

# The Step Functions State Machine
resource "aws_sfn_state_machine" "demo_state_machine" {
  name     = "demo-lambda-state-machine"
  role_arn = aws_iam_role.sfn_role.arn

  # Amazon States Language (ASL) Definition
  definition = jsonencode({
    Comment = "A State Machine that invokes a Lambda function."
    StartAt = "InvokeLambdaTask"
    States = {
      InvokeLambdaTask = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          "FunctionName" = aws_lambda_function.demo_lambda.arn
          "Payload.$"    = "$"
        }
        # Automatically unpack the response payload from Lambda
        OutputPath = "$.Payload"
        End        = true
      }
    }
  })
}

# ==========================================
# 3. OUTPUTS
# ==========================================

output "lambda_function_arn" {
  description = "ARN of the Lambda Function"
  value       = aws_lambda_function.demo_lambda.arn
}

output "state_machine_arn" {
  description = "ARN of the Step Functions State Machine"
  value       = aws_sfn_state_machine.demo_state_machine.arn
}
```

---

### How to deployment and test

1. **Initialize Terraform:**
   ```bash
   terraform init
   ```

2. **Apply the configuration:**
   ```bash
   terraform apply
   ```

3. **Test the State Machine via AWS CLI:**
   You can start an execution of your new State Machine to test if it successfully invokes the Lambda function:
   ```bash
   aws stepfunctions start-execution \
     --state-machine-arn <STATE_MACHINE_ARN_FROM_OUTPUT> \
     --input '{"greeting": "Hello World"}'
   ```

4. **Clean up resources:**
   ```bash
   terraform destroy
   ```