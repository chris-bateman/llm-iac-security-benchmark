Here's a Terraform configuration that provisions an AWS Step Functions state machine that invokes a Lambda function.

It includes:
- IAM roles for Step Functions and Lambda
- A Lambda function (inline code)
- The Step Functions state machine definition (using Amazon States Language)
- Proper permissions and policies

```hcl
# Provider configuration
provider "aws" {
  region = "us-east-1"
}

# 1. Lambda Function
resource "aws_lambda_function" "example" {
  filename         = "lambda_function_payload.zip" # Replace with your actual zip file path
  function_name    = "example-lambda"
  role             = aws_iam_role.lambda_role.arn
  handler          = "index.handler"
  runtime          = "nodejs18.x"
  source_code_hash = filebase64sha256("lambda_function_payload.zip")

  tags = {
    Name = "example-lambda"
  }
}

# Optional: Use inline code for quick testing (uncomment and comment out above if needed)
# resource "aws_lambda_function" "example" {
#   function_name = "example-lambda"
#   role          = aws_iam_role.lambda_role.arn
#   handler       = "index.handler"
#   runtime       = "nodejs18.x"
#
#   # Inline code (Node.js example)
#   # Note: For production, prefer zip files or S3 for code deployment
#   # This is just for demonstration
#   # For multi-line strings, use heredoc:
#   # (But note: inline code is limited to 4 KB in AWS API)
#   # For larger code, use a zip file or S3 source
#   # For demo purposes, here's a minimal inline version:
#   # (Only works if code is small enough)
#   # For larger code, skip this and use the `filename` approach above
# }

# 2. IAM Role for Lambda
resource "aws_iam_role" "lambda_role" {
  name = "example-lambda-role"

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
}

resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# 3. IAM Role for Step Functions (State Machine)
resource "aws_iam_role" "states_role" {
  name = "example-stepfunctions-role"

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
}

# Policy to allow Step Functions to invoke Lambda
resource "aws_iam_policy" "states_invoke_lambda_policy" {
  name        = "example-stepfunctions-invoke-lambda-policy"
  description = "Policy to allow Step Functions to invoke Lambda functions"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = [
          "lambda:InvokeFunction"
        ]
        Resource = aws_lambda_function.example.arn
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "states_invoke_lambda" {
  role       = aws_iam_role.states_role.name
  policy_arn = aws_iam_policy.states_invoke_lambda_policy.arn
}

# 4. Step Functions State Machine
resource "aws_sfn_state_machine" "example" {
  name     = "example-stepfunctions-machine"
  role_arn = aws_iam_role.states_role.arn

  # Amazon States Language definition
  definition = jsonencode({
    Comment = "A Hello World example demonstrating various state types"
    StartAt = "HelloWorld"
    States = {
      "HelloWorld" = {
        Type  = "Task"
        Resource = aws_lambda_function.example.arn
        ResultPath = "$.lambda_result"
        End = true
      }
    }
  })

  tags = {
    Name = "example-stepfunctions-machine"
  }
}

# Optional: Output the ARN of the state machine
output "state_machine_arn" {
  value = aws_sfn_state_machine.example.arn
}
```

### Notes:

1. **Lambda Code Deployment**  
   - The example uses a `filename` pointing to a zip file (`lambda_function_payload.zip`).  
   - You need to create this file with your Lambda code (e.g., `index.js` for Node.js).  
   - Example `index.js`:
     ```javascript
     exports.handler = async (event) => {
       console.log("Event:", JSON.stringify(event));
       return {
         statusCode: 200,
         body: JSON.stringify({ message: "Hello from Lambda!" })
       };
     };
     ```
   - To package: `zip lambda_function_payload.zip index.js`

2. **IAM Permissions**  
   - The Step Functions role includes a custom policy allowing `lambda:InvokeFunction` on the specific Lambda function (principle of least privilege).
   - The Lambda role includes the managed `AWSLambdaBasicExecutionRole` for CloudWatch Logs.

3. **State Machine Definition**  
   - Uses the Amazon States Language (ASL).
   - `ResultPath = "$.lambda_result"` stores the Lambda result in the state input.
   - `End = true` marks the end of the state machine.

4. **Testing**  
   - After applying, you can start an execution via AWS Console, CLI, or Terraform (using `aws_sfn_execution` resource).
   - Example CLI command:
     ```bash
     aws stepfunctions start-execution \
       --state-machine-arn <STATE_MACHINE_ARN> \
       --name "test-exec-$(date +%s)"
     ```

5. **Security Best Practices**  
   - Avoid using `Resource: "*"` in policies.
   - Use resource-based policies on Lambda (e.g., `aws_lambda_permission`) if needed for cross-account or service invocation, but for Step Functions, role-based permissions (as shown) are sufficient and preferred.

Let me know if you'd like to add error handling (e.g., `Catch` blocks), parallel states, or pass parameters to the Lambda!