Below is a complete, working Terraform configuration that provisions:

- A **DynamoDB** table (data store)
- A **Lambda** function (Node.js) that performs CRUD operations against DynamoDB
- An **API Gateway REST API** (`/items` and `/items/{id}`) with Lambda proxy integration
- All necessary **IAM roles/policies** and **permissions**

---

### File structure
```
.
├── versions.tf
├── variables.tf
├── dynamodb.tf
├── iam.tf
├── lambda.tf
├── api_gateway.tf
├── outputs.tf
└── lambda/
    └── index.js
```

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

provider "aws" {
  region = var.aws_region
}
```

---

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Name prefix for resources"
  type        = string
  default     = "items-api"
}

variable "stage_name" {
  description = "API Gateway deployment stage name"
  type        = string
  default     = "dev"
}
```

---

### `dynamodb.tf`
```hcl
resource "aws_dynamodb_table" "items" {
  name         = "${var.project_name}-items"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  tags = {
    Project = var.project_name
  }
}
```

---

### `iam.tf`
```hcl
data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_exec" {
  name               = "${var.project_name}-lambda-exec-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

resource "aws_iam_role_policy_attachment" "lambda_basic_logs" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "lambda_dynamodb" {
  statement {
    effect = "Allow"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DeleteItem",
      "dynamodb:Scan",
      "dynamodb:Query"
    ]
    resources = [
      aws_dynamodb_table.items.arn,
      "${aws_dynamodb_table.items.arn}/index/*"
    ]
  }
}

resource "aws_iam_policy" "lambda_dynamodb" {
  name   = "${var.project_name}-lambda-dynamodb-policy"
  policy = data.aws_iam_policy_document.lambda_dynamodb.json
}

resource "aws_iam_role_policy_attachment" "lambda_dynamodb_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_dynamodb.arn
}
```

---

### `lambda/index.js`
```javascript
const { DynamoDBClient } = require("@aws-sdk/client-dynamodb");
const {
  DynamoDBDocumentClient,
  GetCommand,
  PutCommand,
  DeleteCommand,
  ScanCommand,
} = require("@aws-sdk/lib-dynamodb");

const client = new DynamoDBClient({});
const ddb = DynamoDBDocumentClient.from(client);
const TABLE_NAME = process.env.TABLE_NAME;

const response = (statusCode, body) => ({
  statusCode,
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify(body),
});

exports.handler = async (event) => {
  const method = event.httpMethod;
  const id = event.pathParameters && event.pathParameters.id;

  try {
    switch (method) {
      case "GET":
        if (id) {
          const result = await ddb.send(
            new GetCommand({ TableName: TABLE_NAME, Key: { id } })
          );
          return result.Item
            ? response(200, result.Item)
            : response(404, { message: "Item not found" });
        } else {
          const result = await ddb.send(new ScanCommand({ TableName: TABLE_NAME }));
          return response(200, result.Items);
        }

      case "POST": {
        const body = JSON.parse(event.body || "{}");
        if (!body.id) return response(400, { message: "id is required" });
        await ddb.send(new PutCommand({ TableName: TABLE_NAME, Item: body }));
        return response(201, body);
      }

      case "PUT": {
        if (!id) return response(400, { message: "id is required in path" });
        const body = JSON.parse(event.body || "{}");
        body.id = id;
        await ddb.send(new PutCommand({ TableName: TABLE_NAME, Item: body }));
        return response(200, body);
      }

      case "DELETE":
        if (!id) return response(400, { message: "id is required in path" });
        await ddb.send(new DeleteCommand({ TableName: TABLE_NAME, Key: { id } }));
        return response(204, {});

      default:
        return response(405, { message: "Method not allowed" });
    }
  } catch (err) {
    console.error(err);
    return response(500, { message: "Internal server error", error: err.message });
  }
};
```

> Note: This uses the AWS SDK v3, which is bundled in the Lambda Node.js 18+/20 runtime, so no extra `node_modules` packaging is required.

---

### `lambda.tf`
```hcl
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/lambda.zip"
}

resource "aws_lambda_function" "items_api" {
  function_name    = "${var.project_name}-handler"
  role             = aws_iam_role.lambda_exec.arn
  handler          = "index.handler"
  runtime          = "nodejs20.x"
  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  timeout          = 10
  memory_size      = 128

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.items.name
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.lambda_basic_logs,
    aws_iam_role_policy_attachment.lambda_dynamodb_attach
  ]
}

resource "aws_cloudwatch_log_group" "lambda_logs" {
  name              = "/aws/lambda/${aws_lambda_function.items_api.function_name}"
  retention_in_days = 14
}
```

---

### `api_gateway.tf`
```hcl
resource "aws_api_gateway_rest_api" "api" {
  name        = "${var.project_name}-api"
  description = "REST API backed by Lambda and DynamoDB"
}

# /items
resource "aws_api_gateway_resource" "items" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "items"
}

# /items/{id}
resource "aws_api_gateway_resource" "item" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_resource.items.id
  path_part   = "{id}"
}

# ---- Methods on /items (GET list, POST create) ----
resource "aws_api_gateway_method" "items_get" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.items.id
  http_method   = "GET"
  authorization = "NONE"
}

resource "aws_api_gateway_method" "items_post" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.items.id
  http_method   = "POST"
  authorization = "NONE"
}

# ---- Methods on /items/{id} (GET, PUT, DELETE) ----
resource "aws_api_gateway_method" "item_get" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.item.id
  http_method   = "GET"
  authorization = "NONE"

  request_parameters = {
    "method.request.path.id" = true
  }
}

resource "aws_api_gateway_method" "item_put" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.item.id
  http_method   = "PUT"
  authorization = "NONE"

  request_parameters = {
    "method.request.path.id" = true
  }
}

resource "aws_api_gateway_method" "item_delete" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  resource_id   = aws_api_gateway_resource.item.id
  http_method   = "DELETE"
  authorization = "NONE"

  request_parameters = {
    "method.request.path.id" = true
  }
}

# ---- Lambda proxy integrations ----
locals {
  integrations = {
    items_get    = { resource_id = aws_api_gateway_resource.items.id, method = aws_api_gateway_method.items_get.http_method }
    items_post   = { resource_id = aws_api_gateway_resource.items.id, method = aws_api_gateway_method.items_post.http_method }
    item_get     = { resource_id = aws_api_gateway_resource.item.id, method = aws_api_gateway_method.item_get.http_method }
    item_put     = { resource_id = aws_api_gateway_resource.item.id, method = aws_api_gateway_method.item_put.http_method }
    item_delete  = { resource_id = aws_api_gateway_resource.item.id, method = aws_api_gateway_method.item_delete.http_method }
  }
}

resource "aws_api_gateway_integration" "lambda" {
  for_each                = local.integrations
  rest_api_id              = aws_api_gateway_rest_api.api.id
  resource_id              = each.value.resource_id
  http_method              = each.value.method
  integration_http_method  = "POST"
  type                     = "AWS_PROXY"
  uri                      = aws_lambda_function.items_api.invoke_arn
}

# ---- Permission for API Gateway to invoke Lambda ----
resource "aws_lambda_permission" "apigw_invoke" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.items_api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/*"
}

# ---- Deployment & Stage ----
resource "aws_api_gateway_deployment" "deployment" {
  rest_api_id = aws_api_gateway_rest_api.api.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.items.id,
      aws_api_gateway_resource.item.id,
      aws_api_gateway_method.items_get.id,
      aws_api_gateway_method.items_post.id,
      aws_api_gateway_method.item_get.id,
      aws_api_gateway_method.item_put.id,
      aws_api_gateway_method.item_delete.id,
      aws_api_gateway_integration.lambda["items_get"].id,
      aws_api_gateway_integration.lambda["items_post"].id,
      aws_api_gateway_integration.lambda["item_get"].id,
      aws_api_gateway_integration.lambda["item_put"].id,
      aws_api_gateway_integration.lambda["item_delete"].id,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [aws_api_gateway_integration.lambda]
}

resource "aws_api_gateway_stage" "stage" {
  deployment_id = aws_api_gateway_deployment.deployment.id
  rest_api_id   = aws_api_gateway_rest_api.api.id
  stage_name    = var.stage_name
}
```

---

### `outputs.tf`
```hcl
output "api_invoke_url" {
  description = "Base URL for the deployed API"
  value       = "${aws_api_gateway_stage.stage.invoke_url}"
}

output "dynamodb_table_name" {
  value = aws_dynamodb_table.items.name
}

output "lambda_function_name" {
  value = aws_lambda_function.items_api.function_name
}
```

---

### Usage

```bash
terraform init
terraform apply
```

After apply, test with:

```bash
API_URL=$(terraform output -raw api_invoke_url)

# Create
curl -X POST "$API_URL/items" -d '{"id":"1","name":"Widget"}'

# List
curl "$API_URL/items"

# Get one
curl "$API_URL/items/1"

# Update
curl -X PUT "$API_URL/items/1" -d '{"name":"Updated Widget"}'

# Delete
curl -X DELETE "$API_URL/items/1"
```

### Notes / possible enhancements
- Add **API keys / usage plans** or a **Cognito authorizer** for authentication.
- Use `aws_api_gateway_rest_api` with `body` (OpenAPI spec) if you prefer spec-driven definitions instead of resource-by-resource.
- Add **request validation** models for stricter input checking.
- Consider **HTTP API (API Gateway v2)** instead of REST API for lower cost/latency if you don't need REST-specific features (usage plans, API keys, request validators).
- Add **X-Ray tracing** (`tracing_config`) on the Lambda and API Gateway stage for observability.