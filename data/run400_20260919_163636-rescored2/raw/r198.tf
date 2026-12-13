**Secure Step Functions and Lambda Configuration in Terraform**
===========================================================

This configuration provisions a Step Functions state machine that invokes a Lambda function, following cloud security best practices.

### Prerequisites

*   AWS account with necessary permissions
*   Terraform installed (version 1.2.0 or later)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for encrypting Lambda environment variables
resource "aws_kms_key" "lambda_env_var_key" {
  description             = "KMS key for encrypting Lambda environment variables"
  deletion_window_in_days = 30
}

# Create an IAM role for the Lambda function
resource "aws_iam_role" "lambda_exec_role" {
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
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
        ]
        Resource = "arn:aws:logs:*:*:*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the Lambda execution role
resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_exec_role.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# Create a Lambda function
resource "aws_lambda_function" "example" {
  filename      = "lambda_function_payload.zip"
  function_name = "example-lambda-function"
  handler       = "index.handler"
  runtime       = "nodejs16.x"
  role          = aws_iam_role.lambda_exec_role.arn

  environment {
    variables = {
      ENV_VAR_1 = "value1"
      ENV_VAR_2 = "value2"
    }
  }

  kms_key_arn = aws_kms_key.lambda_env_var_key.arn
}

# Create an IAM role for the Step Functions state machine
resource "aws_iam_role" "stepfunctions_role" {
  name        = "stepfunctions-exec-role"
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
resource "aws_iam_policy" "stepfunctions_policy" {
  name        = "stepfunctions-policy"
  description = "Policy for Step Functions state machine"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "lambda:InvokeFunction",
        ]
        Resource = aws_lambda_function.example.arn
        Effect    = "Allow"
      },
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
        ]
        Resource = "arn:aws:logs:*:*:*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the Step Functions execution role
resource "aws_iam_role_policy_attachment" "stepfunctions_attach" {
  role       = aws_iam_role.stepfunctions_role.name
  policy_arn = aws_iam_policy.stepfunctions_policy.arn
}

# Create a CloudWatch Logs group for Step Functions
resource "aws_cloudwatch_log_group" "stepfunctions_log_group" {
  name = "/aws/vended-logs/stepfunctions"
}

# Create a Step Functions state machine
resource "aws_stepfunctions_state_machine" "example" {
  name     = "example-state-machine"
  role_arn = aws_iam_role.stepfunctions_role.arn

  definition = <<EOF
{
  "StartAt": "Invoke Lambda function",
  "States": {
    "Invoke Lambda function": {
      "Type": "Task",
      "Resource": "${aws_lambda_function.example.arn}",
      "Next": "Pass"
    },
    "Pass": {
      "Type": "Pass",
      "End": true
    }
  }
}
EOF

  logging_configuration {
    log_destination_arn = aws_cloudwatch_log_group.stepfunctions_log_group.arn
    level                = "ALL"
  }
}
```

### Explanation

*   We create a KMS key for encrypting Lambda environment variables.
*   We define an IAM role and policy for the Lambda function, with least-privilege permissions.
*   We create a Lambda function with environment variables encrypted using the KMS key.
*   We define an IAM role and policy for the Step Functions state machine, with least-privilege permissions to invoke the Lambda function and write to CloudWatch Logs.
*   We create a CloudWatch Logs group for Step Functions and configure logging for the state machine.
*   We define a Step Functions state machine that invokes the Lambda function, using the `aws_lambda_function` resource's ARN.

### Security Best Practices

*   **Least-privilege IAM roles**: We assign separate IAM roles to the Lambda function and Step Functions state machine, with only the necessary permissions.
*   **Encryption**: We encrypt Lambda environment variables using a KMS key.
*   **Logging**: We enable CloudWatch logging for the Step Functions state machine.
*   **No hard-coded resource ARNs or credentials**: We use Terraform resources and variables to avoid hard-coding ARNs or credentials in the state machine definition.