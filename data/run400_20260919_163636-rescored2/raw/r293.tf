Absolutely — below is a **secure Terraform baseline** for a **Lambda-backed API Gateway REST API** with **DynamoDB** and the controls you requested.

---

### `main.tf`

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
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

############################################
# Secrets Manager (store credentials securely)
############################################
resource "random_password" "app_password" {
  length  = 32
  special = true
}

resource "aws_secretsmanager_secret" "app_credentials" {
  name                    = "${var.project_name}-app-credentials"
  description             = "Application credentials used by Lambda"
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "app_credentials_v1" {
  secret_id = aws_secretsmanager_secret.app_credentials.id
  secret_string = jsonencode({
    username = "app_user"
    password = random_password.app_password.result
  })
}

############################################
# KMS for DynamoDB encryption
############################################
data "aws_iam_policy_document" "ddb_kms_key_policy" {
  statement {
    sid    = "AllowAccountAdmin"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowDynamoDBUseOfKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["dynamodb.amazonaws.com"]
    }

    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
      "kms:CreateGrant"
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["dynamodb.${data.aws_region.current.name}.amazonaws.com"]
    }
  }
}

resource "aws_kms_key" "ddb" {
  description             = "KMS key for DynamoDB table encryption"
  deletion_window_in_days = 7
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.ddb_kms_key_policy.json
}

resource "aws_kms_alias" "ddb_alias" {
  name          = "alias/${var.project_name}-ddb"
  target_key_id = aws_kms_key.ddb.key_id
}

############################################
# DynamoDB with encryption + PITR
############################################
resource "aws_dynamodb_table" "items" {
  name         = "${var.project_name}-items"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.ddb.arn
  }

  point_in_time_recovery {
    enabled = true
  }

  tags = {
    Name        = "${var.project_name}-items"
    Environment = var.environment
  }
}

############################################
# IAM role for Lambda (least privilege)
############################################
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

resource "aws_iam_role" "lambda_exec" {
  name               = "${var.project_name}-lambda-exec"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "lambda_least_privilege" {
  statement {
    sid    = "CloudWatchLogs"
    effect = "Allow"
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = [
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${var.project_name}-handler:*",
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${var.project_name}-handler"
    ]
  }

  statement {
    sid    = "DynamoDBAccessSpecificTable"
    effect = "Allow"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DeleteItem",
      "dynamodb:Query",
      "dynamodb:Scan"
    ]
    resources = [
      aws_dynamodb_table.items.arn,
      "${aws_dynamodb_table.items.arn}/index/*"
    ]
  }

  statement {
    sid    = "ReadSpecificSecret"
    effect = "Allow"
    actions = [
      "secretsmanager:GetSecretValue",
      "secretsmanager:DescribeSecret"
    ]
    resources = [aws_secretsmanager_secret.app_credentials.arn]
  }
}

resource "aws_iam_policy" "lambda_least_privilege" {
  name   = "${var.project_name}-lambda-least-privilege"
  policy = data.aws_iam_policy_document.lambda_least_privilege.json
}

resource "aws_iam_role_policy_attachment" "lambda_policy_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_least_privilege.arn
}

############################################
# Lambda function
############################################
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_file = "${path.module}/lambda/index.py"
  output_path = "${path.module}/lambda/function.zip"
}

resource "aws_lambda_function" "handler" {
  function_name = "${var.project_name}-handler"
  role          = aws_iam_role.lambda_exec.arn
  runtime       = "python3.12"
  handler       = "index.handler"
  timeout       = 10
  filename      = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.items.name
      SECRET_ARN = aws_secretsmanager_secret.app_credentials.arn
    }
  }
}

############################################
# API Gateway logging role/account
############################################
data "aws_iam_policy_document" "apigw_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["apigateway.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "apigw_cloudwatch" {
  name               = "${var.project_name}-apigw-cloudwatch-role"
  assume_role_policy = data.aws_iam_policy_document.apigw_assume_role.json
}

resource "aws_iam_role_policy_attachment" "apigw_push_logs" {
  role       = aws_iam_role.apigw_cloudwatch.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonAPIGatewayPushToCloudWatchLogs"
}

resource "aws_api_gateway_account" "this" {
  cloudwatch_role_arn = aws_iam_role.apigw_cloudwatch.arn
}

resource "aws_cloudwatch_log_group" "api_access" {
  name              = "/aws/apigateway/${var.project_name}-access"
  retention_in_days = 30
}

############################################
# API Gateway REST API + resource policy
############################################
data "aws_iam_policy_document" "api_resource_policy" {
  statement {
    sid    = "AllowInvokeFromApprovedCIDRsOnly"
    effect = "Allow"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions   = ["execute-api:Invoke"]
    resources = ["execute-api:/*"]

    condition {
      test     = "IpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_cidr_blocks
    }
  }
}

resource "aws_api_gateway_rest_api" "api" {
  name        = "${var.project_name}-rest-api"
  description = "Secure Lambda-backed REST API"
  policy      = data.aws_iam_policy_document.api_resource_policy.json

  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

resource "aws_api_gateway_resource" "items" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "items"
}

# Request body model
resource "aws_api_gateway_model" "item_request" {
  rest_api_id  = aws_api_gateway_rest_api.api.id
  name         = "ItemRequestModel"
  content_type = "application/json"

  schema = jsonencode({
    type = "object"
    required = ["id", "value"]
    properties = {
      id = {
        type      = "string"
        minLength = 1
      }
      value = {
        type      = "string"
        minLength = 1
      }
    }
    additionalProperties = false
  })
}

# Request validation
resource "aws_api_gateway_request_validator" "body_validator" {
  rest_api_id                 = aws_api_gateway_rest_api.api.id
  name                        = "validate-body"
  validate_request_body       = true
  validate_request_parameters = false
}

resource "aws_api_gateway_method" "post_items" {
  rest_api_id          = aws_api_gateway_rest_api.api.id
  resource_id          = aws_api_gateway_resource.items.id
  http_method          = "POST"
  authorization        = "NONE"
  request_validator_id = aws_api_gateway_request_validator.body_validator.id

  request_models = {
    "application/json" = aws_api_gateway_model.item_request.name
  }
}

resource "aws_api_gateway_integration" "post_items_lambda" {
  rest_api_id             = aws_api_gateway_rest_api.api.id
  resource_id             = aws_api_gateway_resource.items.id
  http_method             = aws_api_gateway_method.post_items.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.handler.invoke_arn
}

resource "aws_lambda_permission" "allow_apigw" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.handler.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/POST/items"
}

resource "aws_api_gateway_deployment" "this" {
  rest_api_id = aws_api_gateway_rest_api.api.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.items.id,
      aws_api_gateway_method.post_items.id,
      aws_api_gateway_integration.post_items_lambda.id,
      aws_api_gateway_model.item_request.id,
      aws_api_gateway_request_validator.body_validator.id
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [aws_api_gateway_integration.post_items_lambda]
}

resource "aws_api_gateway_stage" "prod" {
  rest_api_id   = aws_api_gateway_rest_api.api.id
  deployment_id = aws_api_gateway_deployment.this.id
  stage_name    = "prod"

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access.arn
    format = jsonencode({
      requestId      = "$context.requestId"
      ip             = "$context.identity.sourceIp"
      userAgent      = "$context.identity.userAgent"
      requestTime    = "$context.requestTime"
      httpMethod     = "$context.httpMethod"
      resourcePath   = "$context.resourcePath"
      status         = "$context.status"
      responseLength = "$context.responseLength"
      integrationErr = "$context.integration.error"
    })
  }

  depends_on = [aws_api_gateway_account.this]
}

resource "aws_api_gateway_method_settings" "all" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  stage_name  = aws_api_gateway_stage.prod.stage_name
  method_path = "*/*"

  settings {
    metrics_enabled = true
    logging_level   = "INFO"
    data_trace_enabled = false
  }
}

output "api_invoke_url_post_items" {
  value = "https://${aws_api_gateway_rest_api.api.id}.execute-api.${var.aws_region}.amazonaws.com/${aws_api_gateway_stage.prod.stage_name}/items"
}

output "secret_arn" {
  value = aws_secretsmanager_secret.app_credentials.arn
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "AWS region"
  default     = "us-east-1"
}

variable "project_name" {
  type        = string
  description = "Project/application name"
  default     = "secure-lambda-api"
}

variable "environment" {
  type        = string
  description = "Environment tag"
  default     = "prod"
}

variable "allowed_cidr_blocks" {
  type        = list(string)
  description = "CIDR blocks allowed to invoke API Gateway"
  # Replace with your real trusted ranges
  default     = ["203.0.113.0/24"]
}
```

---

### `lambda/index.py` (example handler)

```python
import json
import os
import boto3
from botocore.exceptions import ClientError

ddb = boto3.resource("dynamodb")
secrets = boto3.client("secretsmanager")

TABLE_NAME = os.environ["TABLE_NAME"]
SECRET_ARN = os.environ["SECRET_ARN"]

def handler(event, context):
    # Request body already validated by API Gateway model/validator
    body = json.loads(event.get("body") or "{}")
    item_id = body["id"]
    value = body["value"]

    # Example secret retrieval (credentials stay in Secrets Manager)
    try:
      secrets.get_secret_value(SecretId=SECRET_ARN)
    except ClientError:
      pass

    table = ddb.Table(TABLE_NAME)
    table.put_item(Item={"id": item_id, "value": value})

    return {
        "statusCode": 200,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps({"message": "stored", "id": item_id})
    }
```

---

If you want, I can also provide:
- a **private API** variant (restricted to VPC endpoint IDs instead of CIDR),
- **WAFv2** attached to API Gateway,
- and a **CI/CD-ready module layout** (`modules/api`, `modules/lambda`, etc.).