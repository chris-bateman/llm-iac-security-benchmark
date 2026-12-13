Absolutely—below is a production-ready Terraform baseline for a **secure serverless REST API** on AWS for Ferncliff Reservations.

It provisions:

- **API Gateway HTTP API** with routes:
  - `GET /availability`
  - `POST /bookings`
- **Lambda** for each route
- **DynamoDB** table for bookings
- **JWT auth** (Cognito or other OIDC issuer)
- **Least-privilege IAM**
- **Encryption at rest** (KMS for DynamoDB + Lambda env vars)
- **CloudWatch logging** + retention
- **X-Ray tracing**
- **AWS WAF** with managed rules + rate limiting
- **Throttling** at API stage

> Assumes you already have Lambda zip artifacts built at `artifacts/check_availability.zip` and `artifacts/create_booking.zip`.

---

### `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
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

variable "project_name" {
  description = "Project/workload name."
  type        = string
  default     = "ferncliff-reservations"
}

variable "environment" {
  description = "Environment name."
  type        = string
  default     = "prod"
}

variable "jwt_issuer" {
  description = "JWT issuer URL (e.g., Cognito user pool issuer)."
  type        = string
}

variable "jwt_audience" {
  description = "JWT audience/client ID expected by the API."
  type        = string
}

variable "allowed_origins" {
  description = "Allowed CORS origins."
  type        = list(string)
  default     = ["https://app.ferncliffreservations.com"]
}

variable "availability_lambda_zip" {
  description = "Path to availability Lambda zip artifact."
  type        = string
  default     = "artifacts/check_availability.zip"
}

variable "booking_lambda_zip" {
  description = "Path to booking Lambda zip artifact."
  type        = string
  default     = "artifacts/create_booking.zip"
}
```

---

### `main.tf`

```hcl
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "Terraform"
      Owner       = "Platform"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name_prefix = "${var.project_name}-${var.environment}"
}

# ---------------------------
# KMS (encryption baseline)
# ---------------------------
resource "aws_kms_key" "app" {
  description             = "KMS key for Ferncliff serverless API data protection"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "app" {
  name          = "alias/${local.name_prefix}"
  target_key_id = aws_kms_key.app.key_id
}

# ---------------------------
# DynamoDB (bookings store)
# ---------------------------
resource "aws_dynamodb_table" "bookings" {
  name         = "${local.name_prefix}-bookings"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "restaurant_id"
  range_key    = "booking_slot"

  attribute {
    name = "restaurant_id"
    type = "S"
  }

  attribute {
    name = "booking_slot"
    type = "S"
  }

  attribute {
    name = "booking_id"
    type = "S"
  }

  global_secondary_index {
    name            = "booking_id_idx"
    hash_key        = "booking_id"
    projection_type = "ALL"
  }

  ttl {
    attribute_name = "ttl_epoch"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.app.arn
  }
}

# ---------------------------
# CloudWatch log groups
# ---------------------------
resource "aws_cloudwatch_log_group" "lambda_availability" {
  name              = "/aws/lambda/${local.name_prefix}-check-availability"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "lambda_booking" {
  name              = "/aws/lambda/${local.name_prefix}-create-booking"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "api_access" {
  name              = "/aws/apigateway/${local.name_prefix}-http-api-access"
  retention_in_days = 30
}

# ---------------------------
# IAM - Lambda assume role
# ---------------------------
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

# Shared policy fragments
data "aws_iam_policy_document" "lambda_base" {
  statement {
    sid = "CloudWatchLogs"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${local.name_prefix}-*:*"]
  }

  statement {
    sid = "XRayWrite"
    actions = [
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords"
    ]
    resources = ["*"]
  }

  statement {
    sid = "UseKMSForEnvDecrypt"
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey"
    ]
    resources = [aws_kms_key.app.arn]
  }
}

# Availability Lambda role/policy (read-only DynamoDB)
resource "aws_iam_role" "availability_lambda_role" {
  name               = "${local.name_prefix}-availability-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "availability_policy_doc" {
  source_policy_documents = [data.aws_iam_policy_document.lambda_base.json]

  statement {
    sid = "ReadBookings"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:Query"
    ]
    resources = [
      aws_dynamodb_table.bookings.arn,
      "${aws_dynamodb_table.bookings.arn}/index/*"
    ]
  }
}

resource "aws_iam_policy" "availability_policy" {
  name   = "${local.name_prefix}-availability-policy"
  policy = data.aws_iam_policy_document.availability_policy_doc.json
}

resource "aws_iam_role_policy_attachment" "availability_attach" {
  role       = aws_iam_role.availability_lambda_role.name
  policy_arn = aws_iam_policy.availability_policy.arn
}

# Booking Lambda role/policy (write + read)
resource "aws_iam_role" "booking_lambda_role" {
  name               = "${local.name_prefix}-booking-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "booking_policy_doc" {
  source_policy_documents = [data.aws_iam_policy_document.lambda_base.json]

  statement {
    sid = "WriteBookings"
    actions = [
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:GetItem",
      "dynamodb:Query"
    ]
    resources = [
      aws_dynamodb_table.bookings.arn,
      "${aws_dynamodb_table.bookings.arn}/index/*"
    ]
  }
}

resource "aws_iam_policy" "booking_policy" {
  name   = "${local.name_prefix}-booking-policy"
  policy = data.aws_iam_policy_document.booking_policy_doc.json
}

resource "aws_iam_role_policy_attachment" "booking_attach" {
  role       = aws_iam_role.booking_lambda_role.name
  policy_arn = aws_iam_policy.booking_policy.arn
}

# ---------------------------
# Lambda functions
# ---------------------------
resource "aws_lambda_function" "check_availability" {
  function_name = "${local.name_prefix}-check-availability"
  role          = aws_iam_role.availability_lambda_role.arn
  runtime       = "python3.12"
  handler       = "handler.lambda_handler"
  filename      = var.availability_lambda_zip
  source_code_hash = filebase64sha256(var.availability_lambda_zip)

  architectures = ["arm64"]
  timeout       = 10
  memory_size   = 256

  kms_key_arn = aws_kms_key.app.arn

  environment {
    variables = {
      BOOKINGS_TABLE = aws_dynamodb_table.bookings.name
      POWERTOOLS_SERVICE_NAME = "check-availability"
      LOG_LEVEL = "INFO"
    }
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.lambda_availability]
}

resource "aws_lambda_function" "create_booking" {
  function_name = "${local.name_prefix}-create-booking"
  role          = aws_iam_role.booking_lambda_role.arn
  runtime       = "python3.12"
  handler       = "handler.lambda_handler"
  filename      = var.booking_lambda_zip
  source_code_hash = filebase64sha256(var.booking_lambda_zip)

  architectures = ["arm64"]
  timeout       = 10
  memory_size   = 256

  kms_key_arn = aws_kms_key.app.arn

  environment {
    variables = {
      BOOKINGS_TABLE = aws_dynamodb_table.bookings.name
      POWERTOOLS_SERVICE_NAME = "create-booking"
      LOG_LEVEL = "INFO"
    }
  }

  tracing_config {
    mode = "Active"
  }

  depends_on = [aws_cloudwatch_log_group.lambda_booking]
}

# ---------------------------
# API Gateway HTTP API
# ---------------------------
resource "aws_apigatewayv2_api" "reservations_api" {
  name          = "${local.name_prefix}-api"
  protocol_type = "HTTP"

  cors_configuration {
    allow_origins = var.allowed_origins
    allow_methods = ["GET", "POST", "OPTIONS"]
    allow_headers = ["Authorization", "Content-Type", "X-Request-Id"]
    max_age       = 3600
  }
}

# JWT authorizer (Cognito or other OIDC-compliant provider)
resource "aws_apigatewayv2_authorizer" "jwt" {
  api_id          = aws_apigatewayv2_api.reservations_api.id
  name            = "${local.name_prefix}-jwt-authorizer"
  authorizer_type = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    audience = [var.jwt_audience]
    issuer   = var.jwt_issuer
  }
}

resource "aws_apigatewayv2_integration" "availability_integration" {
  api_id                 = aws_apigatewayv2_api.reservations_api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.check_availability.invoke_arn
  integration_method     = "POST"
  payload_format_version = "2.0"
  timeout_milliseconds   = 10000
}

resource "aws_apigatewayv2_integration" "booking_integration" {
  api_id                 = aws_apigatewayv2_api.reservations_api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.create_booking.invoke_arn
  integration_method     = "POST"
  payload_format_version = "2.0"
  timeout_milliseconds   = 10000
}

resource "aws_apigatewayv2_route" "get_availability" {
  api_id             = aws_apigatewayv2_api.reservations_api.id
  route_key          = "GET /availability"
  target             = "integrations/${aws_apigatewayv2_integration.availability_integration.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.jwt.id
}

resource "aws_apigatewayv2_route" "post_bookings" {
  api_id             = aws_apigatewayv2_api.reservations_api.id
  route_key          = "POST /bookings"
  target             = "integrations/${aws_apigatewayv2_integration.booking_integration.id}"
  authorization_type = "JWT"
  authorizer_id      = aws_apigatewayv2_authorizer.jwt.id
}

resource "aws_apigatewayv2_stage" "prod" {
  api_id      = aws_apigatewayv2_api.reservations_api.id
  name        = var.environment
  auto_deploy = true

  default_route_settings {
    detailed_metrics_enabled = true
    throttling_burst_limit   = 100
    throttling_rate_limit    = 50
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access.arn
    format = jsonencode({
      requestId      = "$context.requestId"
      ip             = "$context.identity.sourceIp"
      requestTime    = "$context.requestTime"
      httpMethod     = "$context.httpMethod"
      routeKey       = "$context.routeKey"
      status         = "$context.status"
      protocol       = "$context.protocol"
      responseLength = "$context.responseLength"
      integrationErr = "$context.integrationErrorMessage"
    })
  }
}

# Permit API Gateway to invoke Lambdas
resource "aws_lambda_permission" "allow_api_invoke_availability" {
  statement_id  = "AllowAPIGatewayInvokeAvailability"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.check_availability.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.reservations_api.execution_arn}/*/*"
}

resource "aws_lambda_permission" "allow_api_invoke_booking" {
  statement_id  = "AllowAPIGatewayInvokeBooking"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.create_booking.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.reservations_api.execution_arn}/*/*"
}

# ---------------------------
# WAF (baseline protection)
# ---------------------------
resource "aws_wafv2_web_acl" "api_waf" {
  name  = "${local.name_prefix}-waf"
  scope = "REGIONAL"

  default_action {
    allow {}
  }

  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 1

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesCommonRuleSet"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "common-rule-set"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "RateLimitPerIP"
    priority = 2

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = 1000
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rate-limit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.name_prefix}-waf"
    sampled_requests_enabled   = true
  }
}

resource "aws_wafv2_web_acl_association" "api_stage_assoc" {
  resource_arn = aws_apigatewayv2_stage.prod.arn
  web_acl_arn  = aws_wafv2_web_acl.api_waf.arn
}

# ---------------------------
# Outputs
# ---------------------------
output "api_base_url" {
  value       = aws_apigatewayv2_stage.prod.invoke_url
  description = "Base URL for Ferncliff Reservations API."
}

output "bookings_table_name" {
  value       = aws_dynamodb_table.bookings.name
  description = "DynamoDB bookings table name."
}
```

---

If you want, I can also generate:

1. minimal Lambda Python handlers for both endpoints,  
2. a `terraform.tfvars` example for Cognito JWT values, and  
3. CI/CD pipeline checks (fmt/validate/tflint/tfsec/checkov) to enforce the same security baseline automatically.