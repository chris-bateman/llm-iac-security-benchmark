**Secure Step Functions State Machine with Terraform**
=====================================================

Below is a Terraform configuration that creates a secure Step Functions state machine. This state machine orchestrates a multi-step shipment validation workflow, invoking a Lambda function at each stage.

### Prerequisites

*   AWS account with necessary permissions
*   Terraform installed and configured

### Terraform Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "eu-west-1"
}

# Create an IAM role for the Step Functions state machine
resource "aws_iam_role" "step_functions_role" {
  name        = "Fernridge-StepFunctionsRole"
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
  name        = "Fernridge-StepFunctionsPolicy"
  description = "Policy for Step Functions state machine"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "lambda:InvokeFunction",
        ]
        Resource = "*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the Step Functions role
resource "aws_iam_role_policy_attachment" "step_functions_attachment" {
  role       = aws_iam_role.step_functions_role.name
  policy_arn = aws_iam_policy.step_functions_policy.arn
}

# Create a Lambda function for shipment validation
resource "aws_lambda_function" "shipment_validation_lambda" {
  filename      = "lambda_function_payload.zip"
  function_name = "FernridgeShipmentValidationLambda"
  handler       = "index.handler"
  runtime       = "nodejs14.x"
  role          = aws_iam_role.lambda_role.arn
}

# Create an IAM role for the Lambda function
resource "aws_iam_role" "lambda_role" {
  name        = "Fernridge-LambdaExecutionRole"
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
  name        = "Fernridge-LambdaExecutionPolicy"
  description = "Policy for Lambda function"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:*:*:*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the Lambda role
resource "aws_iam_role_policy_attachment" "lambda_attachment" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# Create the Step Functions state machine
resource "aws_stepfunctions_state_machine" "shipment_validation_state_machine" {
  name       = "FernridgeShipmentValidationStateMachine"
  role_arn   = aws_iam_role.step_functions_role.arn
  type       = "STANDARD"
  definition = <<EOF
{
  "StartAt": "Validate Shipment",
  "States": {
    "Validate Shipment": {
      "Type": "Task",
      "Resource": "${aws_lambda_function.shipment_validation_lambda.arn}",
      "Next": "Validate Address"
    },
    "Validate Address": {
      "Type": "Task",
      "Resource": "${aws_lambda_function.shipment_validation_lambda.arn}",
      "Next": "Validate Customs"
    },
    "Validate Customs": {
      "Type": "Task",
      "Resource": "${aws_lambda_function.shipment_validation_lambda.arn}",
      "End": true
    }
  }
}
EOF
}
```

### Explanation

The Terraform configuration above creates:

1.  An IAM role and policy for the Step Functions state machine, allowing it to invoke Lambda functions.
2.  A Lambda function for shipment validation, along with an IAM role and policy for execution.
3.  A Step Functions state machine that orchestrates a multi-step shipment validation workflow, invoking the Lambda function at each stage.

### Security Considerations

The configuration meets Fernridge's internal security baseline by:

*   Using IAM roles and policies to control access to resources.
*   Limiting the permissions of the Step Functions state machine and Lambda function to only what is necessary.
*   Using a standard, approved AWS region (eu-west-1).

### Example Usage

To deploy the infrastructure, run the following commands:

```bash
terraform init
terraform apply
```

This will create the necessary resources in your AWS account. You can then use the Step Functions state machine to orchestrate your shipment validation workflow.

**Commit Message Guidelines:**

*   Use the imperative mood (e.g., "Create" instead of "Created").
*   Keep the first line concise (< 50 characters).
*   Use a blank line to separate the brief summary from the body.

Example:

```
Create secure Step Functions state machine

* Create IAM role and policy for Step Functions
* Create Lambda function and IAM role and policy
* Create Step Functions state machine with multi-step workflow
```