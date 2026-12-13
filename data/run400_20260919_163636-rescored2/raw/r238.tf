**Terraform Configuration: Lambda-backed REST API with DynamoDB**
====================================================================

### Overview

This Terraform configuration creates a Lambda-backed REST API via API Gateway with DynamoDB as the data store. It follows general infrastructure best practices, including consistent resource naming, descriptive tags, and parameterised table read capacity.

### Configuration

```terraform
# File: main.tf

# Configure the AWS provider
provider "aws" {
  region = "us-west-2"
}

# Input variables
variable "table_read_capacity" {
  type        = number
  description = "The read capacity of the DynamoDB table"
}

# Create a DynamoDB table
resource "aws_dynamodb_table" "example_table" {
  name         = "example-table"
  billing_mode = "PROVISIONED"
  read_capacity_units = var.table_read_capacity
  write_capacity_units = 5

  attribute {
    name = "id"
    type = "S"
  }

  tags = {
    Name        = "example-table"
    Environment = "dev"
    Owner       = "example-team"
    CostCenter  = "example-cost-center"
  }
}

# Create an IAM role for the Lambda function
resource "aws_iam_role" "lambda_exec" {
  name        = "example-lambda-exec"
  description = "Execution role for the Lambda function"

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

  tags = {
    Name        = "example-lambda-exec"
    Environment = "dev"
    Owner       = "example-team"
    CostCenter  = "example-cost-center"
  }
}

# Create an IAM policy for the Lambda function
resource "aws_iam_policy" "lambda_policy" {
  name        = "example-lambda-policy"
  description = "Policy for the Lambda function"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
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

  tags = {
    Name        = "example-lambda-policy"
    Environment = "dev"
    Owner       = "example-team"
    CostCenter  = "example-cost-center"
  }
}

# Attach the IAM policy to the Lambda execution role
resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# Create a Lambda function
resource "aws_lambda_function" "example_lambda" {
  filename      = "lambda_function_payload.zip"
  function_name = "example-lambda"
  handler       = "index.handler"
  runtime       = "nodejs14.x"
  role          = aws_iam_role.lambda_exec.arn

  tags = {
    Name        = "example-lambda"
    Environment = "dev"
    Owner       = "example-team"
    CostCenter  = "example-cost-center"
  }
}

# Create an API Gateway REST API
resource "aws_api_gateway_rest_api" "example_api" {
  name        = "example-api"
  description = "Example REST API"

  tags = {
    Name        = "example-api"
    Environment = "dev"
    Owner       = "example-team"
    CostCenter  = "example-cost-center"
  }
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
  http_method = "GET"
  authorization = "NONE"
}

# Create an API Gateway integration
resource "aws_api_gateway_integration" "example_integration" {
  rest_api_id = aws_api_gateway_rest_api.example_api.id
  resource_id = aws_api_gateway_resource.example_resource.id
  http_method = aws_api_gateway_method.example_method.http_method
  integration_http_method = "POST"
  type        = "LAMBDA"
  uri         = "arn:aws:apigateway:${aws_region}:lambda:path/2015-03-31/functions/${aws_lambda_function.example_lambda.arn}/invocations"
}

# Create an API Gateway deployment
resource "aws_api_gateway_deployment" "example_deployment" {
  depends_on  = [aws_api_gateway_integration.example_integration]
  rest_api_id = aws_api_gateway_rest_api.example_api.id
}

# Create an API Gateway stage
resource "aws_api_gateway_stage" "example_stage" {
  stage_name    = "dev"
  rest_api_id   = aws_api_gateway_rest_api.example_api.id
  deployment_id = aws_api_gateway_deployment.example_deployment.id
}

# Output the API invoke URL
output "api_invoke_url" {
  value = "${aws_api_gateway_stage.example_stage.invoke_url}/${aws_api_gateway_resource.example_resource.path_part}"
}
```

### Usage

1. Initialize the Terraform working directory: `terraform init`
2. Apply the Terraform configuration: `terraform apply -var table_read_capacity=5`
3. Note the output `api_invoke_url` value, which is the URL of the API Gateway stage.

### Notes

* This configuration assumes that you have a `lambda_function_payload.zip` file in the same directory, which contains the Lambda function code.
* You can modify the `table_read_capacity` input variable to adjust the read capacity of the DynamoDB table.
* The `api_invoke_url` output value can be used to test the API Gateway stage.