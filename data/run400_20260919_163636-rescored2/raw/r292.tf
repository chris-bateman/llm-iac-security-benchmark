Absolutely — here’s a complete Terraform example that provisions:

- **DynamoDB table**
- **Lambda function** (Python)
- **API Gateway REST API** with Lambda proxy integration
- Required **IAM roles/policies**
- Stage deployment (`prod`)

You can drop this into a `main.tf` and run `terraform init && terraform apply`.

```hcl
terraform {
  required_version = ">= 1.5.0"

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

############################
# Variables
############################
variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "project_name" {
  type    = string
  default = "lambda-rest-ddb"
}

############################
# DynamoDB
############################
resource "aws_dynamodb_table" "items" {
  name         = "${var.project_name}-items"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }
}

############################
# IAM for Lambda
############################
resource "aws_iam_role" "lambda_exec" {
  name = "${var.project_name}-lambda-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "lambda.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_basic_logs" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "lambda_ddb_policy" {
  name = "${var.project_name}-lambda-ddb-policy"
  role = aws_iam_role.lambda_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:Scan",
        "dynamodb:DeleteItem",
        "dynamodb:UpdateItem"
      ]
      Resource = aws_dynamodb_table.items.arn
    }]
  })
}

############################
# Lambda code package
############################
locals {
  lambda_code = <<-PYTHON
import json
import os
import uuid
import boto3

table_name = os.environ["TABLE_NAME"]
ddb = boto3.resource("dynamodb")
table = ddb.Table(table_name)

def resp(status, body):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body)
    }

def lambda_handler(event, context):
    method = event.get("httpMethod")
    path_params = event.get("pathParameters") or {}

    try:
        if method == "GET" and "id" in path_params:
            item_id = path_params["id"]
            result = table.get_item(Key={"id": item_id})
            item = result.get("Item")
            if not item:
                return resp(404, {"message": "Not found"})
            return resp(200, item)

        if method == "GET":
            result = table.scan()
            return resp(200, result.get("Items", []))

        if method == "POST":
            payload = json.loads(event.get("body") or "{}")
            item = {
                "id": str(uuid.uuid4()),
                "name": payload.get("name", "unnamed")
            }
            table.put_item(Item=item)
            return resp(201, item)

        if method == "DELETE" and "id" in path_params:
            item_id = path_params["id"]
            table.delete_item(Key={"id": item_id})
            return resp(204, {})

        return resp(405, {"message": f"Method {method} not allowed"})
    except Exception as e:
        return resp(500, {"message": str(e)})
PYTHON
}

data "archive_file" "lambda_zip" {
  type        = "zip"
  output_path = "${path.module}/lambda.zip"

  source {
    content  = local.lambda_code
    filename = "lambda_function.py"
  }
}

resource "aws_lambda_function" "api_handler" {
  function_name    = "${var.project_name}-handler"
  role             = aws_iam_role.lambda_exec.arn
  runtime          = "python3.12"
  handler          = "lambda_function.lambda_handler"
  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  timeout          = 10

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.items.name
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.lambda_basic_logs,
    aws_iam_role_policy.lambda_ddb_policy
  ]
}

############################
# API Gateway REST API
############################
resource "aws_api_gateway_rest_api" "this" {
  name = "${var.project_name}-api"
}

# /items
resource "aws_api_gateway_resource" "items" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_rest_api.this.root_resource_id
  path_part   = "items"
}

# /items/{id}
resource "aws_api_gateway_resource" "item_id" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_resource.items.id
  path_part   = "{id}"
}

# ANY /items
resource "aws_api_gateway_method" "items_any" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  resource_id   = aws_api_gateway_resource.items.id
  http_method   = "ANY"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "items_any" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_resource.items.id
  http_method             = aws_api_gateway_method.items_any.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

# ANY /items/{id}
resource "aws_api_gateway_method" "item_id_any" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  resource_id   = aws_api_gateway_resource.item_id.id
  http_method   = "ANY"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "item_id_any" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_resource.item_id.id
  http_method             = aws_api_gateway_method.item_id_any.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

# Allow API Gateway to invoke Lambda
resource "aws_lambda_permission" "allow_apigw" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_handler.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.this.execution_arn}/*/*"
}

# Deploy + stage
resource "aws_api_gateway_deployment" "this" {
  rest_api_id = aws_api_gateway_rest_api.this.id

  triggers = {
    redeploy = sha1(jsonencode([
      aws_api_gateway_integration.items_any.id,
      aws_api_gateway_integration.item_id_any.id
    ]))
  }

  depends_on = [
    aws_api_gateway_integration.items_any,
    aws_api_gateway_integration.item_id_any
  ]
}

resource "aws_api_gateway_stage" "prod" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  deployment_id = aws_api_gateway_deployment.this.id
  stage_name    = "prod"
}

############################
# Outputs
############################
output "api_base_url" {
  value = "https://${aws_api_gateway_rest_api.this.id}.execute-api.${var.aws_region}.amazonaws.com/${aws_api_gateway_stage.prod.stage_name}"
}

output "table_name" {
  value = aws_dynamodb_table.items.name
}
```

### Quick test commands

After apply, Terraform prints `api_base_url`:

```bash
# Create item
curl -X POST "$API/items" -H "Content-Type: application/json" -d '{"name":"example"}'

# List items
curl "$API/items"

# Get by id
curl "$API/items/<id>"
```

If you want, I can also generate a version split into `main.tf`, `variables.tf`, and `outputs.tf`, or add CORS support.