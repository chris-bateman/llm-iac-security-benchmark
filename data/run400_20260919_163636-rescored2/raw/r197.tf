**Step Functions State Machine with Lambda Invocation in Terraform**
====================================================================

This Terraform configuration provisions a Step Functions state machine that invokes a Lambda function. We'll use the AWS provider to create the necessary resources.

**Prerequisites**
---------------

* AWS account with necessary credentials
* Terraform installed on your machine

**Configuration**
----------------

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a Lambda function
resource "aws_lambda_function" "example" {
  filename      = "lambda_function_payload.zip"
  function_name = "example-lambda-function"
  handler       = "index.handler"
  runtime       = "nodejs14.x"
  role          = aws_iam_role.lambda_exec.arn
}

# Create an IAM role for the Lambda function
resource "aws_iam_role" "lambda_exec" {
  name        = "lambda-exec-role"
  description = "Execution role for Lambda function"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

# Create an IAM policy for the Lambda function
resource "aws_iam_policy" "lambda_policy" {
  name        = "lambda-policy"
  description = "Policy for Lambda function"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "logs:CreateLogGroup"
        Effect = "Allow"
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Action = "logs:CreateLogStream"
        Effect = "Allow"
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Action = "logs:PutLogEvents"
        Effect = "Allow"
        Resource = "arn:aws:logs:*:*:*"
      }
    ]
  })
}

# Attach the IAM policy to the Lambda execution role
resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# Create a Step Functions state machine
resource "aws_sfn_state_machine" "example" {
  name       = "example-state-machine"
  role_arn   = aws_iam_role.step_functions.arn
  type       = "STANDARD"
  definition = jsonencode({
    StartAt = "Invoke Lambda function"

    States = {
      "Invoke Lambda function" = {
        Type     = "Task"
        Resource = aws_lambda_function.example.arn
        End      = true
      }
    }
  })
}

# Create an IAM role for the Step Functions state machine
resource "aws_iam_role" "step_functions" {
  name        = "step-functions-role"
  description = "Execution role for Step Functions state machine"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "states.amazonaws.com"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

# Create an IAM policy for the Step Functions state machine
resource "aws_iam_policy" "step_functions_policy" {
  name        = "step-functions-policy"
  description = "Policy for Step Functions state machine"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "lambda:InvokeFunction"
        Effect = "Allow"
        Resource = aws_lambda_function.example.arn
      }
    ]
  })
}

# Attach the IAM policy to the Step Functions execution role
resource "aws_iam_role_policy_attachment" "step_functions_attach" {
  role       = aws_iam_role.step_functions.name
  policy_arn = aws_iam_policy.step_functions_policy.arn
}
```

**Explanation**
---------------

This configuration creates:

1. A Lambda function with an IAM execution role and policy.
2. A Step Functions state machine with an IAM execution role and policy.
3. The Step Functions state machine invokes the Lambda function.

**Note**: Make sure to replace the `lambda_function_payload.zip` file with your actual Lambda function code.

**Example Use Case**
--------------------

To deploy this configuration, run the following commands:

```bash
terraform init
terraform apply
```

This will create the necessary resources in your AWS account. You can then verify that the Step Functions state machine invokes the Lambda function successfully.

**Cleanup**
------------

To delete the resources created by this configuration, run:

```bash
terraform destroy
```