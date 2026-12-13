Below is an example Terraform configuration that sets up a simple REST API using AWS API Gateway, AWS Lambda, and Amazon DynamoDB. This example assumes you have already configured your AWS credentials.

```hcl
provider "aws" {
  region = "us-west-2"
}

# DynamoDB Table
resource "aws_dynamodb_table" "items" {
  name           = "items"
  billing_mode   = "PAY_PER_REQUEST"
  hash_key       = "id"

  attribute {
    name = "id"
    type = "S"
  }
}

# IAM Role for Lambda
resource "aws_iam_role" "lambda_exec" {
  name        = "lambda_exec"
  description = "Execution role for Lambda"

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

# IAM Policy for Lambda
resource "aws_iam_policy" "lambda_policy" {
  name        = "lambda_policy"
  description = "Policy for Lambda execution"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Effect   = "Allow"
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Action = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:UpdateItem",
          "dynamodb:DeleteItem"
        ]
        Effect   = "Allow"
        Resource = aws_dynamodb_table.items.arn
      }
    ]
  })
}

# Lambda Function
resource "aws_lambda_function" "api_lambda" {
  filename      = "lambda_function_payload.zip"
  function_name = "api_lambda"
  handler       = "index.handler"
  runtime       = "nodejs14.x"
  role          = aws_iam_role.lambda_exec.arn
}

# IAM Role Policy Attachment for Lambda
resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# API Gateway REST API
resource "aws_api_gateway_rest_api" "api" {
  name        = "api"
  description = "REST API for items"
}

# API Gateway Resource
resource "aws_api_gateway_resource" "resource" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id  = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "items"
}

# API Gateway Method
resource "aws_api_gateway_method" "method" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.resource.id
  http_method = "GET"
  authorization = "NONE"
}

# API Gateway Integration
resource "aws_api_gateway_integration" "integration" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.resource.id
  http_method = aws_api_gateway_method.method.http_method
  integration_http_method = "POST"
  type        = "LAMBDA"
  uri         = "arn:aws:apigateway:${aws_region}:lambda:path/2015-03-31/functions/${aws_lambda_function.api_lambda.arn}/invocations"
}

# API Gateway Deployment
resource "aws_api_gateway_deployment" "deployment" {
  depends_on  = [aws_api_gateway_integration.integration]
  rest_api_id = aws_api_gateway_rest_api.api.id
  stage_name  = "test"
}

# Lambda Permission for API Gateway
resource "aws_lambda_permission" "api_gw_lambda_perm" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_lambda.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/*/*"
}
```

**Note**: 

*   You need to replace `"lambda_function_payload.zip"` with the path to your actual Lambda function code zip file.
*   Make sure your Lambda function code is in a file named `index.js` (or whatever you specify in the `handler` parameter of `aws_lambda_function`) and it exports a handler function that can be invoked by API Gateway.
*   The IAM role and policy created here are minimal and may need to be adjusted based on your specific requirements.

**Steps to deploy**:

1.  Initialize Terraform: `terraform init`
2.  Plan the deployment: `terraform plan`
3.  Apply the configuration: `terraform apply`

After deploying, you can find the URL of your API in the AWS Management Console or by running `terraform output`.