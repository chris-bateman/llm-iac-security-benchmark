Here's a Terraform configuration that implements a Lambda-backed REST API using API Gateway with DynamoDB as the data store, following infrastructure best practices:

```hcl
# Variables
variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "table_read_capacity" {
  description = "Provisioned read capacity units for the DynamoDB table"
  type        = number
  default     = 5
}

variable "table_write_capacity" {
  description = "Provisioned write capacity units for the DynamoDB table"
  type        = number
  default     = 5
}

variable "lambda_function_name" {
  description = "Name of the Lambda function"
  type        = string
  default     = "user-api-handler"
}

variable "api_name" {
  description = "Name of the API Gateway REST API"
  type        = string
  default     = "user-api"
}

# Provider configuration
provider "aws" {
  region = "us-east-1"
}

# DynamoDB Table
resource "aws_dynamodb_table" "users" {
  name         = "${var.environment}-${var.lambda_function_name}-table"
  billing_mode = "PROVISIONED"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  read_capacity  = var.table_read_capacity
  write_capacity = var.table_write_capacity

  tags = {
    Name        = "${var.environment}-${var.lambda_function_name}-table"
    Environment = var.environment
    Service     = "dynamodb"
    ManagedBy   = "terraform"
  }
}

# IAM Role for Lambda
resource "aws_iam_role" "lambda_execution" {
  name = "${var.environment}-${var.lambda_function_name}-role"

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
    Name        = "${var.environment}-${var.lambda_function_name}-role"
    Environment = var.environment
    Service     = "iam"
    ManagedBy   = "terraform"
  }
}

# IAM Policy for Lambda to access DynamoDB
resource "aws_iam_policy" "lambda_dynamodb_access" {
  name        = "${var.environment}-${var.lambda_function_name}-dynamodb-policy"
  description = "Policy to allow Lambda to access DynamoDB table"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:UpdateItem",
          "dynamodb:DeleteItem",
          "dynamodb:Query",
          "dynamodb:Scan"
        ],
        Resource = "${aws_dynamodb_table.users.arn}"
      },
      {
        Effect = "Allow",
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ],
        Resource = "arn:aws:logs:*:*:*"
      }
    ]
  })

  tags = {
    Name        = "${var.environment}-${var.lambda_function_name}-dynamodb-policy"
    Environment = var.environment
    Service     = "iam"
    ManagedBy   = "terraform"
  }
}

# Attach policy to role
resource "aws_iam_role_policy_attachment" "lambda_dynamodb_attach" {
  role       = aws_iam_role.lambda_execution.name
  policy_arn = aws_iam_policy.lambda_dynamodb_access.arn
}

# Lambda Function
resource "aws_lambda_function" "api_handler" {
  function_name = "${var.environment}-${var.lambda_function_name}"
  runtime       = "nodejs18.x"
  handler       = "index.handler"
  role          = aws_iam_role.lambda_execution.arn
  filename      = "lambda.zip" # Replace with actual path to your Lambda deployment package

  environment {
    variables = {
      DYNAMODB_TABLE_NAME = aws_dynamodb_table.users.name
    }
  }

  tags = {
    Name        = "${var.environment}-${var.lambda_function_name}"
    Environment = var.environment
    Service     = "lambda"
    ManagedBy   = "terraform"
  }
}

# API Gateway REST API
resource "aws_api_gateway_rest_api" "api" {
  name        = "${var.environment}-${var.api_name}"
  description = "REST API for user management"

  tags = {
    Name        = "${var.environment}-${var.api_name}"
    Environment = var.environment
    Service     = "apigateway"
    ManagedBy   = "terraform"
  }
}

# API Gateway Resource (users)
resource "aws_api_gateway_resource" "users" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "users"
}

# API Gateway Method (GET /users)
resource "aws_api_gateway_method" "get_users" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.users.id
  http_method   = "GET"
  authorization = "NONE"
}

# API Gateway Integration (Lambda)
resource "aws_api_gateway_integration" "lambda_integration" {
  rest_api_id             = aws_api_gateway_rest_api.api.id
  resource_id             = aws_api_gateway_resource.users.id
  http_method             = aws_api_gateway_method.get_users.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

# API Gateway Deployment
resource "aws_api_gateway_deployment" "api_deployment" {
  rest_api_id = aws_api_gateway_rest_api.api.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_rest_api.api.id,
      aws_api_gateway_resource.users.id,
      aws_api_gateway_method.get_users.id,
      aws_api_gateway_integration.lambda_integration.id,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [
    aws_api_gateway_integration.lambda_integration
  ]
}

# Permission for API Gateway to invoke Lambda
resource "aws_lambda_permission" "apigw_invoke" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_handler.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/*/*"
}

# Output API invoke URL
output "api_invoke_url" {
  description = "Base URL of the deployed API Gateway"
  value       = "${aws_api_gateway_deployment.api_deployment.invoke_url}/users"
}
```

## Key Features and Best Practices Implemented:

1. **Consistent Naming**: Resources use a consistent pattern: `${environment}-${service}-${purpose}` (e.g., `dev-user-api-handler-role`)

2. **Descriptive Tags**: All resources include:
   - `Name` (human-readable identifier)
   - `Environment` (for environment separation)
   - `Service` (for service categorization)
   - `ManagedBy` (to indicate infrastructure-as-code management)

3. **Parameterization**: 
   - `table_read_capacity` and `table_write_capacity` are input variables
   - Other configurable values like environment, function name, and API name are also parameterized

4. **Security**:
   - Least-privilege IAM policies for Lambda (only DynamoDB operations needed)
   - Proper IAM role for Lambda execution
   - API Gateway permission to invoke Lambda

5. **Reliability**:
   - Deployment triggers to automatically redeploy on API changes
   - `create_before_destroy` lifecycle for deployments
   - Proper dependency management with `depends_on`

6. **Output**: Exposes the API invoke URL for easy access

## Notes for Deployment:

1. **Lambda Code**: Replace `filename = "lambda.zip"` with the actual path to your Lambda deployment package. You can use `archive_file` data source or `archive_file` provisioner to create the zip automatically.

2. **Lambda Function Code**: Your Lambda function should handle the API Gateway event format and interact with DynamoDB using the `DYNAMODB_TABLE_NAME` environment variable.

3. **API Gateway Stage**: For production, consider adding an explicit `aws_api_gateway_stage` resource to control deployment stages.

4. **Custom Domain**: For production, you might want to add a custom domain name and base path mapping.

5. **API Gateway Logging**: Consider enabling CloudWatch logging for API Gateway for better observability.

6. **DynamoDB Capacity**: For production workloads, consider using `billing_mode = "PAY_PER_REQUEST"` instead of provisioned capacity unless you have predictable traffic patterns.

This configuration provides a solid foundation that you can extend with additional resources (POST, PUT, DELETE methods, path parameters, request validation, etc.) as needed.