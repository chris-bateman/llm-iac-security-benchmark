# Terraform: Lambda-backed REST API with DynamoDB

Below is a modular, production-oriented configuration split across logical files. It follows these best practices:

- **Consistent naming** via a `locals.tf` naming convention (`${project}-${environment}-<resource>`)
- **Standard tagging** merged into every resource for cost allocation/ownership
- **Parameterized DynamoDB read capacity** (and write capacity for symmetry) as input variables
- **Least-privilege IAM** scoped to the specific table and log group
- **Output of the invoke URL** for downstream consumption

---

## `versions.tf`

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

## `variables.tf`

```hcl
variable "project_name" {
  description = "Short name used as a prefix for all resources"
  type        = string
  default     = "orders-api"
}

variable "environment" {
  description = "Deployment environment (dev, staging, prod)"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "owner" {
  description = "Team or individual responsible for this stack (tagging/cost allocation)"
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center code for billing allocation"
  type        = string
  default     = "CC-1234"
}

variable "dynamodb_read_capacity" {
  description = "Provisioned read capacity units for the DynamoDB table"
  type        = number
  default     = 5

  validation {
    condition     = var.dynamodb_read_capacity > 0
    error_message = "dynamodb_read_capacity must be greater than 0."
  }
}

variable "dynamodb_write_capacity" {
  description = "Provisioned write capacity units for the DynamoDB table"
  type        = number
  default     = 5
}

variable "lambda_runtime" {
  description = "Lambda runtime identifier"
  type        = string
  default     = "nodejs18.x"
}

variable "lambda_timeout" {
  description = "Lambda function timeout in seconds"
  type        = number
  default     = 10
}

variable "lambda_memory_size" {
  description = "Lambda function memory allocation in MB"
  type        = number
  default     = 128
}

variable "log_retention_days" {
  description = "CloudWatch log retention in days"
  type        = number
  default     = 14
}
```

---

## `locals.tf`

```hcl
locals {
  # Consistent naming prefix used across all resources
  name_prefix = "${var.project_name}-${var.environment}"

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "terraform"
  }
}
```

---

## `dynamodb.tf`

```hcl
resource "aws_dynamodb_table" "items" {
  name         = "${local.name_prefix}-items"
  billing_mode = "PROVISIONED"

  read_capacity  = var.dynamodb_read_capacity
  write_capacity = var.dynamodb_write_capacity

  hash_key = "id"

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
```

---

## `iam.tf`

```hcl
data "aws_caller_identity" "current" {}

resource "aws_iam_role" "lambda_exec" {
  name = "${local.name_prefix}-lambda-role"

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

  tags = local.common_tags
}

# Scoped CloudWatch Logs permissions
resource "aws_iam_role_policy" "lambda_logging" {
  name = "${local.name_prefix}-lambda-logging"
  role = aws_iam_role.lambda_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents"
      ]
      Resource = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${local.name_prefix}-handler:*"
    }]
  })
}

# Scoped DynamoDB permissions (least privilege - table-specific)
resource "aws_iam_role_policy" "lambda_dynamodb" {
  name = "${local.name_prefix}-lambda-dynamodb"
  role = aws_iam_role.lambda_exec.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:UpdateItem",
        "dynamodb:DeleteItem",
        "dynamodb:Query",
        "dynamodb:Scan"
      ]
      Resource = [
        aws_dynamodb_table.items.arn,
        "${aws_dynamodb_table.items.arn}/index/*"
      ]
    }]
  })
}
```

---

## `lambda.tf`

```hcl
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/build/lambda.zip"
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.name_prefix}-handler"
  retention_in_days = var.log_retention_days
  tags              = local.common_tags
}

resource "aws_lambda_function" "api_handler" {
  function_name = "${local.name_prefix}-handler"
  role          = aws_iam_role.lambda_exec.arn
  handler       = "index.handler"
  runtime       = var.lambda_runtime
  timeout       = var.lambda_timeout
  memory_size   = var.lambda_memory_size

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  environment {
    variables = {
      TABLE_NAME  = aws_dynamodb_table.items.name
      ENVIRONMENT = var.environment
    }
  }

  depends_on = [aws_cloudwatch_log_group.lambda]

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-handler"
  })
}
```

**`lambda/index.js`** (sample handler — replace with real business logic):

```javascript
const { DynamoDBClient } = require("@aws-sdk/client-dynamodb");
const { DynamoDBDocumentClient, GetCommand, PutCommand } = require("@aws-sdk/lib-dynamodb");

const client = DynamoDBDocumentClient.from(new DynamoDBClient({}));
const TABLE_NAME = process.env.TABLE_NAME;

exports.handler = async (event) => {
  const method = event.httpMethod;
  const id = event.pathParameters && event.pathParameters.id;

  try {
    if (method === "GET" && id) {
      const result = await client.send(new GetCommand({ TableName: TABLE_NAME, Key: { id } }));
      return { statusCode: 200, body: JSON.stringify(result.Item || {}) };
    }

    if (method === "POST") {
      const body = JSON.parse(event.body || "{}");
      await client.send(new PutCommand({ TableName: TABLE_NAME, Item: body }));
      return { statusCode: 201, body: JSON.stringify(body) };
    }

    return { statusCode: 400, body: "Unsupported method" };
  } catch (err) {
    return { statusCode: 500, body: JSON.stringify({ error: err.message }) };
  }
};
```

---

## `api_gateway.tf`

```hcl
resource "aws_api_gateway_rest_api" "this" {
  name        = "${local.name_prefix}-api"
  description = "REST API for ${var.project_name} (${var.environment})"

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  tags = local.common_tags
}

resource "aws_api_gateway_resource" "proxy" {
  rest_api_id = aws_api_gateway_rest_api.this.id
  parent_id   = aws_api_gateway_rest_api.this.root_resource_id
  path_part   = "{proxy+}"
}

resource "aws_api_gateway_method" "proxy_any" {
  rest_api_id      = aws_api_gateway_rest_api.this.id
  resource_id      = aws_api_gateway_resource.proxy.id
  http_method      = "ANY"
  authorization    = "NONE"
  api_key_required = false
}

resource "aws_api_gateway_integration" "lambda_proxy" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_resource.proxy.id
  http_method             = aws_api_gateway_method.proxy_any.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

# Root method to allow calls to the base path ("/")
resource "aws_api_gateway_method" "root_any" {
  rest_api_id   = aws_api_gateway_rest_api.this.id
  resource_id   = aws_api_gateway_rest_api.this.root_resource_id
  http_method   = "ANY"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "root_lambda_proxy" {
  rest_api_id             = aws_api_gateway_rest_api.this.id
  resource_id             = aws_api_gateway_rest_api.this.root_resource_id
  http_method             = aws_api_gateway_method.root_any.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api_handler.invoke_arn
}

resource "aws_lambda_permission" "apigw_invoke" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api_handler.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.this.execution_arn}/*/*"
}

resource "aws_api_gateway_deployment" "this" {
  rest_api_id = aws_api_gateway_rest_api.this.id

  # Force redeploy whenever the API structure changes
  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.proxy.id,
      aws_api_gateway_method.proxy_any.id,
      aws_api_gateway_integration.lambda_proxy.id,
      aws_api_gateway_method.root_any.id,
      aws_api_gateway_integration.root_lambda_proxy.id,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [
    aws_api_gateway_integration.lambda_proxy,
    aws_api_gateway_integration.root_lambda_proxy,
  ]
}

resource "aws_api_gateway_stage" "this" {
  deployment_id = aws_api_gateway_deployment.this.id
  rest_api_id   = aws_api_gateway_rest_api.this.id
  stage_name    = var.environment

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-stage"
  })
}
```

---

## `outputs.tf`

```hcl
output "api_invoke_url" {
  description = "Base invoke URL for the deployed API Gateway stage"
  value       = aws_api_gateway_stage.this.invoke_url
}

output "dynamodb_table_name" {
  description = "Name of the DynamoDB table backing the API"
  value       = aws_dynamodb_table.items.name
}

output "lambda_function_name" {
  description = "Name of the Lambda function handling API requests"
  value       = aws_lambda_function.api_handler.function_name
}
```

---

## Usage

```bash
mkdir -p lambda
# place index.js from above into ./lambda/index.js

terraform init
terraform plan -var="dynamodb_read_capacity=10" -var="environment=staging"
terraform apply
```

### Notes / extension points
- To decouple scaling from a fixed `read_capacity`, consider adding an `aws_appautoscaling_target`/`policy` pair keyed off `var.dynamodb_read_capacity` as the minimum, or switch `billing_mode` to `PAY_PER_REQUEST` if provisioned capacity isn't a hard requirement.
- Add a `variables.tfvars` per environment (`dev.tfvars`, `prod.tfvars`) to avoid hardcoding environment-specific values on the CLI.
- For multi-account setups, add a remote backend (S3 + DynamoDB lock table) in `versions.tf`'s `backend` block.