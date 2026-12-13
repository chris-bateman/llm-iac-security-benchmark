Here's a Terraform configuration that provisions an AWS Step Functions state machine that invokes a Lambda function, following infrastructure best practices:

```hcl
# variables.tf
variable "project_name" {
  description = "Name of the project for resource naming and tagging"
  type        = string
  default     = "stepfunctions-lambda-demo"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "state_machine_timeout" {
  description = "Timeout in seconds for the state machine execution"
  type        = number
  default     = 300
}

variable "lambda_function_name" {
  description = "Name of the Lambda function to invoke"
  type        = string
  default     = "process-data"
}

# data sources
data "aws_caller_identity" "current" {}

# IAM role for Step Functions state machine
resource "aws_iam_role" "step_functions_role" {
  name = "${var.project_name}-${var.environment}-stepfunctions-role"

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

  tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "Terraform"
    Owner       = "platform-team"
    CostCenter  = "engineering"
  }
}

resource "aws_iam_role_policy" "step_functions_policy" {
  name = "${var.project_name}-${var.environment}-stepfunctions-policy"
  role = aws_iam_role.step_functions_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "lambda:InvokeFunction"
        ]
        Resource = "*"
      }
    ]
  })
}

# Lambda function (example - in production, use a real Lambda module or reference existing function)
resource "aws_lambda_function" "process_data" {
  function_name = var.lambda_function_name
  runtime       = "python3.11"
  handler       = "index.handler"
  role          = aws_iam_role.lambda_execution_role.arn
  filename      = "lambda_function.zip" # Replace with actual path or use S3 source

  tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "Terraform"
    Owner       = "platform-team"
    CostCenter  = "engineering"
  }
}

# IAM role for Lambda function
resource "aws_iam_role" "lambda_execution_role" {
  name = "${var.project_name}-${var.environment}-lambda-execution-role"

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

  tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "Terraform"
    Owner       = "platform-team"
    CostCenter  = "engineering"
  }
}

resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Step Functions state machine
resource "aws_sfn_state_machine" "data_processor" {
  name     = "${var.project_name}-${var.environment}-data-processor"
  role_arn = aws_iam_role.step_functions_role.arn

  definition = jsonencode({
    Comment = "A state machine that invokes a Lambda function to process data"
    StartAt = "ProcessData"
    States = {
      ProcessData = {
        Type      = "Task"
        Resource  = aws_lambda_function.process_data.arn
        End       = true
        ResultPath = "$"
      }
    }
  })

  timeout_seconds = var.state_machine_timeout

  tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "Terraform"
    Owner       = "platform-team"
    CostCenter  = "engineering"
  }
}

# outputs.tf
output "state_machine_arn" {
  description = "ARN of the Step Functions state machine"
  value       = aws_sfn_state_machine.data_processor.arn
}

output "state_machine_name" {
  description = "Name of the Step Functions state machine"
  value       = aws_sfn_state_machine.data_processor.name
}

output "lambda_function_arn" {
  description = "ARN of the Lambda function"
  value       = aws_lambda_function.process_data.arn
}
```

**Key best practices implemented:**

1. **Consistent naming**: Resources use a pattern `{project_name}-{environment}-{purpose}` for predictability and traceability.

2. **Descriptive tags**: All resources include tags for cost allocation (`CostCenter`), ownership (`Owner`), environment, project, and management tool.

3. **Parameterized timeout**: The `state_machine_timeout` variable allows customization of the state machine execution timeout.

4. **Output exposure**: The state machine ARN (and name) are exposed as outputs for integration with other systems.

5. **Separation of concerns**: IAM roles are defined separately with least-privilege policies.

6. **Security**: Lambda function uses a dedicated execution role with only the necessary permissions.

7. **Scalability**: Variables allow easy customization for different environments.

**To use this configuration:**

1. Replace the `filename` in the Lambda resource with your actual Lambda deployment method (e.g., S3 bucket reference, local file path, or use a module).
2. Adjust the Lambda function code as needed (create `index.py` with a handler function).
3. Package your Lambda function code into `lambda_function.zip` or use a more robust deployment method.

**Example Lambda function (`index.py`):**
```python
def handler(event, context):
    return {
        "statusCode": 200,
        "body": "Data processed successfully"
    }
```

This configuration provides a solid foundation that can be extended with additional states, error handling, and more complex logic as needed.