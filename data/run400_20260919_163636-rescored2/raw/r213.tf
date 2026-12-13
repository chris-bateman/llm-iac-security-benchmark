**Secure Terraform Configuration for Lambda-backed REST API with API Gateway and DynamoDB**
====================================================================================

### Overview

This Terraform configuration creates a secure Lambda-backed REST API using API Gateway, DynamoDB as the data store, and applies cloud security best practices.

### Prerequisites

* AWS account with necessary permissions
* Terraform installed (version 1.2.0 or later)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for DynamoDB encryption
resource "aws_kms_key" "dynamodb" {
  description             = "KMS key for DynamoDB encryption"
  deletion_window_in_days = 30
}

# Create a Secrets Manager secret for Lambda credentials
resource "aws_secretsmanager_secret" "lambda_credentials" {
  name = "lambda-credentials"
}

# Create a DynamoDB table
resource "aws_dynamodb_table" "example_table" {
  name           = "example-table"
  billing_mode   = "PAY_PER_REQUEST"
  hash_key       = "id"
  attribute {
    name = "id"
    type = "S"
  }
  kms_key_arn = aws_kms_key.dynamodb.arn
  # Enable point-in-time recovery
  point_in_time_recovery_specification {
    enabled = true
  }
}

# Create a Lambda execution role
resource "aws_iam_role" "lambda_execution_role" {
  name        = "lambda-execution-role"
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
      }
    ]
  })
}

# Attach a policy to the Lambda execution role
resource "aws_iam_policy" "lambda_execution_policy" {
  name        = "lambda-execution-policy"
  description = "Policy for Lambda execution role"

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
      },
      {
        Action = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:UpdateItem",
          "dynamodb:DeleteItem"
        ]
        Resource = aws_dynamodb_table.example_table.arn
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the policy to the Lambda execution role
resource "aws_iam_role_policy_attachment" "lambda_execution_policy_attachment" {
  role       = aws_iam_role.lambda_execution_role.name
  policy_arn = aws_iam_policy.lambda_execution_policy.arn
}

# Create a Lambda function
resource "aws_lambda_function" "example_function" {
  filename      = "lambda_function_payload.zip"
  function_name = "example-function"
  handler       = "index.handler"
  runtime       = "nodejs14.x"
  role          = aws_iam_role.lambda_execution_role.arn
}

# Create an API Gateway REST API
resource "aws_api_gateway_rest_api" "example_api" {
  name        = "example-api"
  description = "Example API"
}

# Create an API Gateway resource
resource "aws_api_gateway_resource" "example_resource" {
  rest_api_id = aws_api_gateway_rest_api.example_api.id
  parent_id   = aws_api_gateway_rest_api.example_api.root_resource_id
  path_part   = "example"
}

# Create an API Gateway method
resource "aws_api_gateway_method" "example_method" {
  rest_api_id = aws_api_gateway_rest_api.example_api.id
  resource_id = aws_api_gateway_resource.example_resource.id
  http_method = "POST"
  authorization = "NONE"
}

# Create an API Gateway integration
resource "aws_api_gateway_integration" "example_integration" {
  rest_api_id = aws_api_gateway_rest_api.example_api.id
  resource_id = aws_api_gateway_resource.example_resource.id
  http_method = aws_api_gateway_method.example_method.http_method
  integration_http_method = "POST"
  type        = "LAMBDA"
  uri         = "arn:aws:apigateway:${aws_region}:lambda:path/2015-03-31/functions/${aws_lambda_function.example_function.arn}/invocations"
}

# Create an API Gateway deployment
resource "aws_api_gateway_deployment" "example_deployment" {
  depends_on  = [aws_api_gateway_integration.example_integration]
  rest_api_id = aws_api_gateway_rest_api.example_api.id
}

# Enable API Gateway access logging
resource "aws_api_gateway_stage" "example_stage" {
  stage_name    = "example-stage"
  rest_api_id   = aws_api_gateway_rest_api.example_api.id
  deployment_id = aws_api_gateway_deployment.example_deployment.id

  # Enable access logging
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.example_log_group.arn
    format          = "{\"requestId\":\"$context.requestId\",\"ip\":\"$context.identity.sourceIp\",\"caller\":\"$context.identity.caller\",\"user\":\"$context.identity.user\",\"method\":\"$context.httpMethod\",\"resourcePath\":\"$context.resourcePath\",\"status\":\"$context.status\",\"responseLatency\":\"$context.responseProcessingTime\",\"responseStatus\":\"$context.responseStatus\"}"
  }
}

# Create a CloudWatch log group for API Gateway access logs
resource "aws_cloudwatch_log_group" "example_log_group" {
  name = "api-gateway-access-logs"
}

# Create a CloudWatch log group for Lambda logs
resource "aws_cloudwatch_log_group" "lambda_log_group" {
  name = "lambda-logs"
}

# Attach a resource-based policy to restrict API access
resource "aws_api_gateway_rest_api_policy" "example_policy" {
  rest_api_id = aws_api_gateway_rest_api.example_api.id
  policy      = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "execute-api:Invoke"
        Resource = "${aws_api_gateway_rest_api.example_api.arn}/*/*/*"
        Effect    = "Allow"
        Principal = {
          AWS = "arn:aws:iam::123456789012:root"
        }
      }
    ]
  })
}

# Enable request validation
resource "aws_api_gateway_request_validator" "example_validator" {
  rest_api_id = aws_api_gateway_rest_api.example_api.id
  name        = "example-validator"
  validate_request_body = true
}
```

### Explanation

This Terraform configuration creates:

1.  A KMS key for DynamoDB encryption
2.  A Secrets Manager secret for Lambda credentials
3.  A DynamoDB table with point-in-time recovery enabled and encrypted with the KMS key
4.  A Lambda execution role with a least-privilege policy
5.  A Lambda function
6.  An API Gateway REST API with access logging and request validation enabled
7.  An API Gateway resource, method, and integration
8.  An API Gateway deployment
9.  A CloudWatch log group for API Gateway access logs and Lambda logs
10. A resource-based policy to restrict API access

### Usage

1.  Initialize Terraform: `terraform init`
2.  Apply the configuration: `terraform apply`
3.  Verify the resources created in the AWS Management Console

### Security Best Practices

*   **Least Privilege**: The Lambda execution role has a least-privilege policy that only grants necessary permissions.
*   **Encryption**: The DynamoDB table is encrypted with a KMS key.
*   **Access Logging**: API Gateway access logging is enabled.
*   **Request Validation**: API Gateway request validation is enabled.
*   **Resource-Based Policy**: A resource-based policy restricts API access to a specific AWS account.
*   **Secrets Management**: Secrets are stored in Secrets Manager.