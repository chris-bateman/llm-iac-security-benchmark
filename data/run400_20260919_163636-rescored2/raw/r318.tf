Great request — here’s a **production-leaning Terraform baseline** for:

- API Gateway (REST API)
- Lambda proxy integration
- DynamoDB table as backing store
- Consistent naming via `locals`
- Descriptive tagging (ownership + cost allocation)
- Parameterized DynamoDB **read capacity**
- API invoke URL output

---

### `versions.tf`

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
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project/workload name used in resource naming."
  type        = string
}

variable "environment" {
  description = "Environment name (e.g., dev, test, prod)."
  type        = string
}

variable "owner" {
  description = "Owning team or individual."
  type        = string
}

variable "cost_center" {
  description = "Cost allocation tag value."
  type        = string
}

variable "table_read_capacity" {
  description = "DynamoDB read capacity units (RCU) for provisioned mode."
  type        = number
  default     = 5
}

variable "table_write_capacity" {
  description = "DynamoDB write capacity units (WCU) for provisioned mode."
  type        = number
  default     = 5
}

variable "api_stage_name" {
  description = "API Gateway deployment stage name."
  type        = string
  default     = "v1"
}

variable "extra_tags" {
  description = "Optional additional tags."
  type        = map(string)
  default     = {}
}
```

---

### `main.tf`

```hcl
provider "aws" {
  region = var.aws_region
}

locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
    },
    var.extra_tags
  )
}

# ----------------------------
# DynamoDB
# ----------------------------
resource "aws_dynamodb_table" "items" {
  name           = "${local.name_prefix}-items"
  billing_mode   = "PROVISIONED"
  read_capacity  = var.table_read_capacity
  write_capacity = var.table_write_capacity
  hash_key       = "id"

  attribute {
    name = "id"
    type = "S"
  }

  tags = local.common_tags
}

# ----------------------------
# Lambda package
# Expects code in ./lambda/index.py
# ----------------------------
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/build/${local.name_prefix}-lambda.zip"
}

resource "aws_iam_role" "lambda_exec" {
  name = "${local.name_prefix}-lambda-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
        Action = "sts:AssumeRole"
      }
    ]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy" "lambda_policy" {
  name = "${local.name_prefix}-lambda-inline-policy"
  role = aws_iam_role.lambda_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "CloudWatchLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Sid    = "DynamoDBAccess"
        Effect = "Allow"
        Action = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:UpdateItem",
          "dynamodb:DeleteItem",
          "dynamodb:Scan",
          "dynamodb:Query"
        ]
        Resource = aws_dynamodb_table.items.arn
      }
    ]
  })
}

resource "aws_lambda_function" "api_handler" {
  function_name    = "${local.name_prefix}-api-handler"
  role             = aws_iam_role.lambda_exec.arn
  handler          = "index.handler"
  runtime          = "python3.12"
  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  timeout          = 10

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.items.name
    }
  }

  tags = local.common_tags
}

# ----------------------------
# API Gateway REST API
# ----------------------------
resource "aws_api_gateway_rest_api" "this" {
  name        = "${local.name_prefix}-rest-api"
  description = "Lambda-backed REST API for ${local.name_prefix}"

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  tags = local.common_tags
}

resource "aws_api_gateway_resource" "items" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_rest_api.this.root_resource_id
  path_part   = "items"
}

resource "aws_api_gateway_method" "items_any" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  resource_id   = aws_api_gateway_resource.items.id
  http_method   = "ANY"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "items_lambda" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_resource.items.id
  http_method             = aws_api_gateway_method.items_any.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

resource "aws_lambda_permission" "allow_apigw" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_handler.function_name
  principal     = "apigateway.amazonaws.com"

  # Allow all methods/resources in this API
  source_arn = "${aws_api_gateway_rest_api.this.execution_arn}/*/*"
}

resource "aws_api_gateway_deployment" "this" {
  rest_api_id = aws_api_gateway_rest_api.this.id

  # Ensures redeploy when integration changes
  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.items.id,
      aws_api_gateway_method.items_any.id,
      aws_api_gateway_integration.items_lambda.id
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [aws_api_gateway_integration.items_lambda]
}

resource "aws_api_gateway_stage" "this" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  deployment_id = aws_api_gateway_deployment.this.id
  stage_name    = var.api_stage_name

  tags = local.common_tags
}
```

---

### `outputs.tf`

```hcl
output "api_invoke_url" {
  description = "Base invoke URL for the deployed REST API stage."
  value       = "https://${aws_api_gateway_rest_api.this.id}.execute-api.${var.aws_region}.amazonaws.com/${aws_api_gateway_stage.this.stage_name}"
}

output "items_endpoint_url" {
  description = "Invoke URL for /items resource."
  value       = "${output.api_invoke_url}/items"
}
```

---

### Minimal Lambda handler expected at `lambda/index.py`

```python
import json
import os
import boto3

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])

def handler(event, context):
    method = event.get("httpMethod", "GET")

    if method == "GET":
        resp = table.scan()
        return {
            "statusCode": 200,
            "headers": {"Content-Type": "application/json"},
            "body": json.dumps(resp.get("Items", []))
        }

    if method == "POST":
        body = json.loads(event.get("body") or "{}")
        item_id = body.get("id")
        if not item_id:
            return {"statusCode": 400, "body": "Missing 'id' in request body"}
        table.put_item(Item=body)
        return {"statusCode": 201, "body": json.dumps({"message": "created", "id": item_id})}

    return {"statusCode": 405, "body": "Method not allowed"}
```

---

If you want, I can also provide a `terraform.tfvars` example and a slightly more hardened version (API access logs, Lambda log retention, X-Ray, and least-privilege IAM narrowed to specific table actions per method).