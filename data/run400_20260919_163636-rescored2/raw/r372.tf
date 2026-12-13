Here's a complete Terraform configuration that creates a Lambda-backed REST API using API Gateway (HTTP API or REST API) with DynamoDB as the data store.

I'll provide two versions:
1. **Modern HTTP API (Recommended)** - Cheaper, simpler, and better performance
2. **Legacy REST API** - If you specifically need REST API features

---

## ✅ Option 1: HTTP API (Recommended)

```hcl
# ==========================================
# Provider & Backend (adjust as needed)
# ==========================================
terraform {
  required_version = ">= 1.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

# ==========================================
# DynamoDB Table
# ==========================================
resource "aws_dynamodb_table" "items" {
  name         = "api-items"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  tags = {
    Name = "API Items Table"
  }
}

# ==========================================
# IAM Role for Lambda (with DynamoDB access)
# ==========================================
data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "lambda_role" {
  name               = "api-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "dynamodb_access" {
  name = "dynamodb-access"
  role = aws_iam_role.lambda_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:UpdateItem",
          "dynamodb:DeleteItem",
          "dynamodb:Query",
          "dynamodb:Scan"
        ]
        Resource = "${aws_dynamodb_table.items.arn}/*"
      }
    ]
  })
}

# ==========================================
# Lambda Function (Python handler)
# ==========================================
resource "aws_lambda_function" "api_handler" {
  filename         = "lambda_function.zip"
  function_name    = "api-items-handler"
  role             = aws_iam_role.lambda_role.arn
  handler          = "lambda_function.handler"
  runtime          = "python3.9"
  source_code_hash = filebase64sha256("lambda_function.zip")

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.items.name
    }
  }

  tags = {
    Name = "API Items Handler"
  }
}

# ==========================================
# API Gateway HTTP API
# ==========================================
resource "aws_apigatewayv2_api" "items_api" {
  name          = "items-http-api"
  protocol_type = "HTTP"
}

# Integration: Lambda Proxy
resource "aws_apigatewayv2_integration" "lambda_integration" {
  api_id             = aws_apigatewayv2_api.items_api.id
  integration_type   = "AWS_PROXY"
  integration_uri    = aws_lambda_function.api_handler.invoke_arn
  integration_method = "POST"
}

# Route: /items (GET, POST)
resource "aws_apigatewayv2_route" "items_collection" {
  api_id    = aws_apigatewayv2_api.items_api.id
  route_key = "ANY /items"
  target    = "integrations/${aws_apigatewayv2_integration.lambda_integration.id}"
}

# Route: /items/{id} (GET, PUT, DELETE)
resource "aws_apigatewayv2_route" "items_by_id" {
  api_id    = aws_apigatewayv2_api.items_api.id
  route_key = "ANY /items/{id}"
  target    = "integrations/${aws_apigatewayv2_integration.lambda_integration.id}"
}

# Default Stage
resource "aws_apigatewayv2_stage" "prod" {
  api_id      = aws_apigatewayv2_api.items_api.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    logging_level = "INFO"
  }
}

# ==========================================
# Lambda Permission for API Gateway
# ==========================================
resource "aws_lambda_permission" "apigw_invoke" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_handler.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.items_api.execution_arn}/*/*"
}

# ==========================================
# Output API Endpoint
# ==========================================
output "api_endpoint" {
  value = aws_apigatewayv2_stage.prod.invoke_url
}
```

### 📁 Lambda Handler (`lambda_function.py`)
```python
import json
import os
import uuid
from datetime import datetime
import boto3

dynamodb = boto3.resource('dynamodb')
table = dynamodb.Table(os.environ['TABLE_NAME'])

def handler(event, context):
    # event structure for HTTP API with LAMBDA_PROXY integration
    method = event['requestContext']['http']['method']
    path = event['requestContext']['http']['path']
    
    # Extract id if present (e.g., /items/123)
    path_parts = path.split('/')
    item_id = path_parts[2] if len(path_parts) > 2 else None

    try:
        if method == 'GET':
            if item_id:
                # Get single item
                response = table.get_item(Key={'id': item_id})
                item = response.get('Item')
                if not item:
                    return {
                        'statusCode': 404,
                        'body': json.dumps({'error': 'Item not found'})
                    }
                return {
                    'statusCode': 200,
                    'body': json.dumps(item)
                }
            else:
                # Scan all items (for demo; use Query in production)
                response = table.scan()
                items = response.get('Items', [])
                return {
                    'statusCode': 200,
                    'body': json.dumps(items)
                }

        elif method == 'POST':
            body = json.loads(event['body']) if event.get('body') else {}
            item_id = item_id or str(uuid.uuid4())
            item = {
                'id': item_id,
                'data': body.get('data', {}),
                'createdAt': datetime.utcnow().isoformat()
            }
            table.put_item(Item=item)
            return {
                'statusCode': 201,
                'body': json.dumps(item)
            }

        elif method == 'PUT':
            if not item_id:
                return {'statusCode': 400, 'body': 'Missing item ID'}
            body = json.loads(event['body']) if event.get('body') else {}
            table.update_item(
                Key={'id': item_id},
                UpdateExpression="SET data = :d, updatedAt = :u",
                ExpressionAttributeValues={
                    ':d': body.get('data', {}),
                    ':u': datetime.utcnow().isoformat()
                },
                ReturnValues="ALL_NEW"
            )
            return {'statusCode': 200, 'body': json.dumps({'id': item_id, 'updated': True})}

        elif method == 'DELETE':
            if not item_id:
                return {'statusCode': 400, 'body': 'Missing item ID'}
            table.delete_item(Key={'id': item_id})
            return {'statusCode': 204, 'body': ''}

        else:
            return {'statusCode': 405, 'body': 'Method not allowed'}

    except Exception as e:
        return {'statusCode': 500, 'body': json.dumps({'error': str(e)})}
```

### 📦 Package Lambda
```bash
# Create zip file (run in same directory)
zip lambda_function.zip lambda_function.py
```

---

## 🔄 Option 2: REST API (Legacy)

If you specifically need REST API (e.g., for custom authorizers, API keys, or usage plans):

```hcl
# Replace the HTTP API section with this REST API block:

resource "aws_api_gateway_rest_api" "items_api" {
  name = "items-rest-api"
}

resource "aws_api_gateway_resource" "items" {
  rest_api_id = aws_api_gateway_rest_api.items_api.id
  parent_id   = aws_api_gateway_rest_api.items_api.root_resource_id
  path_part   = "items"
}

resource "aws_api_gateway_resource" "item_by_id" {
  rest_api_id = aws_api_gateway_rest_api.items_api.id
  parent_id   = aws_api_gateway_resource.items.id
  path_part   = "{id}"
}

# Lambda Integration
resource "aws_api_gateway_integration" "lambda" {
  rest_api_id             = aws_api_gateway_rest_api.items_api.id
  resource_id             = aws_api_gateway_resource.items.id
  http_method             = "ANY"
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

resource "aws_api_gateway_integration" "lambda_by_id" {
  rest_api_id             = aws_api_gateway_rest_api.items_api.id
  resource_id             = aws_api_gateway_resource.item_by_id.id
  http_method             = "ANY"
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

# Methods (required for REST API)
resource "aws_api_gateway_method" "items" {
  rest_api_id   = aws_api_gateway_rest_api.items_api.id
  resource_id   = aws_api_gateway_resource.items.id
  http_method   = "ANY"
  authorization = "NONE"
}

resource "aws_api_gateway_method" "items_by_id" {
  rest_api_id   = aws_api_gateway_rest_api.items_api.id
  resource_id   = aws_api_gateway_resource.item_by_id.id
  http_method   = "ANY"
  authorization = "NONE"
}

# Deployment
resource "aws_api_gateway_deployment" "items" {
  rest_api_id = aws_api_gateway_rest_api.items_api.id
  depends_on = [
    aws_api_gateway_integration.lambda,
    aws_api_gateway_integration.lambda_by_id
  ]
}

resource "aws_api_gateway_stage" "prod" {
  deployment_id = aws_api_gateway_deployment.items.id
  rest_api_id   = aws_api_gateway_rest_api.items_api.id
  stage_name    = "prod"
}

# Lambda Permission (update source_arn)
resource "aws_lambda_permission" "apigw_invoke_rest" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_handler.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.items_api.execution_arn}/*"
}
```

---

## 🔐 Security Notes

1. **IAM Permissions**: The Lambda role has minimal DynamoDB permissions (only on the table's items).
2. **CORS**: For browser access, add CORS headers in your Lambda response:
   ```python
   'headers': {
       'Access-Control-Allow-Origin': '*',
       'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
       'Access-Control-Allow-Headers': 'Content-Type'
   }
   ```
3. **Input Validation**: Add validation in Lambda (e.g., check `id` format, sanitize inputs).
4. **Production**: Replace `Scan` with `Query`, add pagination, and use environment-specific tables.

---

## 🚀 Usage

1. Run `terraform init && terraform apply`
2. Use the `api_endpoint` output to call your API:
   ```bash
   # Create item
   curl -X POST https://<api-id>.execute-api.us-east-1.amazonaws.com/items \
     -H "Content-Type: application/json" \
     -d '{"data": {"name": "test"}}'

   # List items
   curl https://<api-id>.execute-api.us-east-1.amazonaws.com/items
   ```

Let me know if you need:
- Custom domain + TLS
- Request validation
- API keys or usage plans
- DynamoDB streams + Lambda for real-time processing