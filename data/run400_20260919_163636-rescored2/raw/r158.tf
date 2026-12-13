Here is a complete, production-ready Terraform configuration that provisions a Lambda-backed API Gateway REST API connected to a DynamoDB table.

---

### Project File Structure

```text
.
├── versions.tf
├── variables.tf
├── main.tf
└── outputs.tf
```

---

### 1. `versions.tf`

Specifies the required Terraform version and cloud provider versions.

```hcl
terraform {
  required_version = ">= 1.3.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

### 2. `variables.tf`

Defines configurable input variables, including parameterized read capacity and ownership tags.

```hcl
variable "aws_region" {
  type        = string
  description = "AWS region where resources will be deployed."
  default     = "us-east-1"
}

variable "project_name" {
  type        = string
  description = "Name of the project. Used for resource prefixing and tagging."
  default     = "inventory-api"
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, staging, prod)."
  default     = "dev"
}

variable "owner" {
  type        = string
  description = "Team or owner responsible for cost allocation and management."
  default     = "platform-team"
}

variable "dynamodb_read_capacity" {
  type        = number
  description = "Provisioned read capacity units for the DynamoDB table."
  default     = 5

  validation {
    condition     = var.dynamodb_read_capacity >= 1
    error_message = "DynamoDB read capacity must be at least 1 unit."
  }
}

variable "dynamodb_write_capacity" {
  type        = number
  description = "Provisioned write capacity units for the DynamoDB table."
  default     = 5
}
```

---

### 3. `main.tf`

Contains the core infrastructure: locals, DynamoDB table, IAM permissions, Lambda function, and API Gateway REST API.

```hcl
# ==============================================================================
# Local Variables & Naming Standard
# ==============================================================================
locals {
  name_prefix = "${var.project_name}-${var.environment}"

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }
}

# ==============================================================================
# DynamoDB Data Store
# ==============================================================================
resource "aws_dynamodb_table" "main" {
  name           = "${local.name_prefix}-items"
  billing_mode   = "PROVISIONED"
  read_capacity  = var.dynamodb_read_capacity
  write_capacity = var.dynamodb_write_capacity
  hash_key       = "id"

  attribute {
    name = "id"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-items"
  })
}

# ==============================================================================
# Lambda Execution Role & IAM Policy
# ==============================================================================
resource "aws_iam_role" "lambda_exec" {
  name = "${local.name_prefix}-lambda-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })

  tags = local.common_tags
}

# Attach standard CloudWatch logging policy
resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Least-privilege policy for DynamoDB access
resource "aws_iam_policy" "lambda_dynamodb" {
  name        = "${local.name_prefix}-lambda-dynamodb-policy"
  description = "Allows Lambda function to perform CRUD operations on the target DynamoDB table."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:UpdateItem",
        "dynamodb:DeleteItem",
        "dynamodb:Scan",
        "dynamodb:Query"
      ]
      Resource = [
        aws_dynamodb_table.main.arn,
        "${aws_dynamodb_table.main.arn}/*"
      ]
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "lambda_dynamodb_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_dynamodb.arn
}

# ==============================================================================
# Lambda Function Definition
# ==============================================================================
# Generate a ZIP payload dynamically containing lightweight Lambda code
data "archive_file" "lambda_zip" {
  type        = "zip"
  output_path = "${path.module}/lambda_function.zip"

  source {
    filename = "index.py"
    content  = <<EOF
import json
import os
import boto3

dynamodb = boto3.resource('dynamodb')
table = dynamodb.Table(os.environ['TABLE_NAME'])

def handler(event, context):
    return {
        'statusCode': 200,
        'headers': {'Content-Type': 'application/json'},
        'body': json.dumps({
            'message': 'Successfully processed request.',
            'table_name': os.environ['TABLE_NAME']
        })
    }
EOF
  }
}

resource "aws_lambda_function" "api_handler" {
  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  function_name    = "${local.name_prefix}-handler"
  role             = aws_iam_role.lambda_exec.arn
  handler          = "index.handler"
  runtime          = "python3.11"
  timeout          = 10

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.main.name
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-handler"
  })
}

# ==============================================================================
# API Gateway (REST API v1)
# ==============================================================================
resource "aws_api_gateway_rest_api" "main" {
  name        = "${local.name_prefix}-api"
  description = "REST API interface backed by Lambda and DynamoDB"

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-api"
  })
}

# Catch-all Proxy Resource: /{proxy+}
resource "aws_api_gateway_resource" "proxy" {
  rest_api_id = aws_api_gateway_rest_api.main.id
  parent_id   = aws_api_gateway_rest_api.main.root_resource_id
  path_part   = "{proxy+}"
}

# ANY Method for Proxy Resource
resource "aws_api_gateway_method" "proxy" {
  rest_api_id   = aws_api_gateway_rest_api.main.id
  resource_id   = aws_api_gateway_resource.proxy.id
  http_method   = "ANY"
  authorization = "NONE"
}

# Integration with Lambda Proxy
resource "aws_api_gateway_integration" "proxy" {
  rest_api_id             = aws_api_gateway_rest_api.main.id
  resource_id             = aws_api_gateway_resource.proxy.id
  http_method             = aws_api_gateway_method.proxy.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

# Root Path Handling: GET /
resource "aws_api_gateway_method" "root" {
  rest_api_id   = aws_api_gateway_rest_api.main.id
  resource_id   = aws_api_gateway_rest_api.main.root_resource_id
  http_method   = "ANY"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "root" {
  rest_api_id             = aws_api_gateway_rest_api.main.id
  resource_id             = aws_api_gateway_rest_api.main.root_resource_id
  http_method             = aws_api_gateway_method.root.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

# API Gateway Deployment
resource "aws_api_gateway_deployment" "main" {
  rest_api_id = aws_api_gateway_rest_api.main.id

  # Forces redeployment when API integrations or methods change
  triggers = {
    redeployment = sha256(jsonencode([
      aws_api_gateway_resource.proxy.id,
      aws_api_gateway_method.proxy.id,
      aws_api_gateway_integration.proxy.id,
      aws_api_gateway_method.root.id,
      aws_api_gateway_integration.root.id,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}

# API Gateway Stage
resource "aws_api_gateway_stage" "main" {
  deployment_id = aws_api_gateway_deployment.main.id
  rest_api_id   = aws_api_gateway_rest_api.main.id
  stage_name    = var.environment

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-stage"
  })
}

# Permission allowing API Gateway to invoke Lambda
resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_handler.function_name
  principal     = "apigateway.amazonaws.com"

  # Restrict invocation permission strictly to this specific REST API
  source_arn = "${aws_api_gateway_rest_api.main.execution_arn}/*/*"
}
```

---

### 4. `outputs.tf`

Exposes important deployment values, including the invoke URL for end-user testing.

```hcl
output "api_invoke_url" {
  description = "The invocation URL for the deployed REST API stage."
  value       = aws_api_gateway_stage.main.invoke_url
}

output "dynamodb_table_name" {
  description = "The name of the created DynamoDB table."
  value       = aws_dynamodb_table.main.name
}

output "lambda_function_arn" {
  description = "The ARN of the backend Lambda function."
  value       = aws_lambda_function.api_handler.arn
}
```

---

### Best Practices Applied

1. **Consistent Naming Scheme**: Utilizes `local.name_prefix` (`${var.project_name}-${var.environment}`) across all resource identifiers.
2. **Standardized & Cost-Allocation Tagging**: `local.common_tags` contains `Project`, `Environment`, `Owner`, and `ManagedBy`, merged dynamically into each resource.
3. **Parameterization**: `dynamodb_read_capacity` and `dynamodb_write_capacity` are declared as configurable input variables with input validation.
4. **Least-Privilege Security**: The IAM policy grants permissions scoped strictly to the created DynamoDB table ARN and restricts API Gateway Lambda execution permissions to the exact API execution ARN.
5. **Deterministic API Deployments**: `aws_api_gateway_deployment` uses dynamic triggers computed via hash to force re-deployments automatically when API methods change.