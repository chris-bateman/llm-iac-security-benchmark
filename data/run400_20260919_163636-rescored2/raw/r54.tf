# Ferncliff Reservations – Secure Serverless REST API (Terraform)

Below is a production-grade Terraform configuration implementing a secure serverless REST API on AWS: **API Gateway (REGIONAL) → Lambda → DynamoDB**, meeting a typical startup security baseline: encryption at rest/in transit, least-privilege IAM, WAF, throttling, logging/tracing, no public S3/secrets exposure, and input validation.

---

## File Layout

```
main.tf
variables.tf
outputs.tf
iam.tf
dynamodb.tf
lambda.tf
apigateway.tf
waf.tf
logging.tf
```

---

### `variables.tf`

```hcl
variable "project_name" {
  default = "ferncliff-reservations"
}

variable "aws_region" {
  default = "us-east-1"
}

variable "stage_name" {
  default = "prod"
}

variable "allowed_cidr" {
  description = "Optional CIDR restriction for admin endpoints"
  default     = "0.0.0.0/0"
}
```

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
  }

  backend "s3" {
    bucket         = "ferncliff-tf-state"
    key            = "reservations/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "ferncliff-tf-locks"
  }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}
```

---

### `dynamodb.tf`

```hcl
resource "aws_kms_key" "ddb_key" {
  description             = "KMS key for Ferncliff reservations DynamoDB table"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_dynamodb_table" "reservations" {
  name         = "${var.project_name}-table"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "PK"
  range_key    = "SK"

  attribute {
    name = "PK"
    type = "S"
  }
  attribute {
    name = "SK"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.ddb_key.arn
  }

  deletion_protection_enabled = true

  tags = {
    Project = var.project_name
    Env     = var.stage_name
  }
}
```

---

### `iam.tf`

```hcl
resource "aws_iam_role" "lambda_exec" {
  name = "${var.project_name}-lambda-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Least-privilege: scoped to specific table + actions only
resource "aws_iam_policy" "lambda_ddb_policy" {
  name = "${var.project_name}-lambda-ddb-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "DynamoDBAccess"
        Effect = "Allow"
        Action = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:Query",
          "dynamodb:ConditionCheckItem"
        ]
        Resource = [
          aws_dynamodb_table.reservations.arn,
          "${aws_dynamodb_table.reservations.arn}/index/*"
        ]
      },
      {
        Sid    = "KMSDecryptEncrypt"
        Effect = "Allow"
        Action = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource = [aws_kms_key.ddb_key.arn]
      },
      {
        Sid    = "Logs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${var.project_name}-*"
      },
      {
        Sid      = "XRay"
        Effect   = "Allow"
        Action   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "attach_ddb_policy" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_ddb_policy.arn
}
```

---

### `lambda.tf`

```hcl
resource "aws_lambda_function" "check_availability" {
  function_name = "${var.project_name}-check-availability"
  role          = aws_iam_role.lambda_exec.arn
  handler       = "check_availability.handler"
  runtime       = "python3.12"
  filename      = "${path.module}/build/check_availability.zip"
  source_code_hash = filebase64sha256("${path.module}/build/check_availability.zip")

  timeout     = 5
  memory_size = 256

  tracing_config {
    mode = "Active"
  }

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.reservations.name
    }
  }

  reserved_concurrent_executions = 20

  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [aws_security_group.lambda_sg.id]
  }
}

resource "aws_lambda_function" "create_booking" {
  function_name = "${var.project_name}-create-booking"
  role          = aws_iam_role.lambda_exec.arn
  handler       = "create_booking.handler"
  runtime       = "python3.12"
  filename      = "${path.module}/build/create_booking.zip"
  source_code_hash = filebase64sha256("${path.module}/build/create_booking.zip")

  timeout     = 5
  memory_size = 256

  tracing_config {
    mode = "Active"
  }

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.reservations.name
    }
  }

  reserved_concurrent_executions = 20

  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [aws_security_group.lambda_sg.id]
  }
}

resource "aws_security_group" "lambda_sg" {
  name   = "${var.project_name}-lambda-sg"
  vpc_id = var.vpc_id

  egress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"] # restrict further to VPC endpoints in practice
  }
}
```

> **Note:** Add `vpc_id` and `private_subnet_ids` variables, or remove `vpc_config` blocks if you prefer Lambda outside VPC with a DynamoDB VPC endpoint not required. For a startup baseline, running Lambda in a VPC with a DynamoDB Gateway Endpoint is recommended to avoid public internet egress for AWS calls.

---

### `apigateway.tf`

```hcl
resource "aws_api_gateway_rest_api" "api" {
  name = "${var.project_name}-api"

  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

# ---- /availability (GET) ----
resource "aws_api_gateway_resource" "availability" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "availability"
}

resource "aws_api_gateway_method" "get_availability" {
  rest_api_id      = aws_api_gateway_rest_api.api.id
  resource_id      = aws_api_gateway_resource.availability.id
  http_method      = "GET"
  authorization    = "AWS_IAM"
  api_key_required = true

  request_validator_id = aws_api_gateway_request_validator.validator.id
  request_parameters = {
    "method.request.querystring.date" = true
  }
}

resource "aws_api_gateway_integration" "get_availability_integration" {
  rest_api_id             = aws_api_gateway_rest_api.api.id
  resource_id             = aws_api_gateway_resource.availability.id
  http_method             = aws_api_gateway_method.get_availability.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.check_availability.invoke_arn
}

# ---- /bookings (POST) ----
resource "aws_api_gateway_resource" "bookings" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "bookings"
}

resource "aws_api_gateway_method" "post_booking" {
  rest_api_id      = aws_api_gateway_rest_api.api.id
  resource_id      = aws_api_gateway_resource.bookings.id
  http_method      = "POST"
  authorization    = "AWS_IAM"
  api_key_required = true

  request_validator_id = aws_api_gateway_request_validator.validator.id
  request_models = {
    "application/json" = aws_api_gateway_model.booking_model.name
  }
}

resource "aws_api_gateway_integration" "post_booking_integration" {
  rest_api_id             = aws_api_gateway_rest_api.api.id
  resource_id             = aws_api_gateway_resource.bookings.id
  http_method             = aws_api_gateway_method.post_booking.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.create_booking.invoke_arn
}

resource "aws_api_gateway_request_validator" "validator" {
  name                        = "${var.project_name}-validator"
  rest_api_id                 = aws_api_gateway_rest_api.api.id
  validate_request_body       = true
  validate_request_parameters = true
}

resource "aws_api_gateway_model" "booking_model" {
  rest_api_id  = aws_api_gateway_rest_api.api.id
  name         = "BookingRequest"
  content_type = "application/json"

  schema = jsonencode({
    "$schema" = "http://json-schema.org/draft-04/schema#"
    type      = "object"
    required  = ["name", "date", "time", "partySize"]
    properties = {
      name      = { type = "string", minLength = 1, maxLength = 100 }
      date      = { type = "string", pattern = "^[0-9]{4}-[0-9]{2}-[0-9]{2}$" }
      time      = { type = "string", pattern = "^[0-9]{2}:[0-9]{2}$" }
      partySize = { type = "integer", minimum = 1, maximum = 20 }
    }
  })
}

# ---- Lambda permissions ----
resource "aws_lambda_permission" "allow_apigw_availability" {
  statement_id  = "AllowAPIGatewayInvokeAvailability"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.check_availability.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/GET/availability"
}

resource "aws_lambda_permission" "allow_apigw_booking" {
  statement_id  = "AllowAPIGatewayInvokeBooking"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.create_booking.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.api.execution_arn}/*/POST/bookings"
}

# ---- Deployment & Stage ----
resource "aws_api_gateway_deployment" "deployment" {
  rest_api_id = aws_api_gateway_rest_api.api.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.availability.id,
      aws_api_gateway_method.get_availability.id,
      aws_api_gateway_integration.get_availability_integration.id,
      aws_api_gateway_resource.bookings.id,
      aws_api_gateway_method.post_booking.id,
      aws_api_gateway_integration.post_booking_integration.id,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "stage" {
  deployment_id = aws_api_gateway_deployment.deployment.id
  rest_api_id   = aws_api_gateway_rest_api.api.id
  stage_name    = var.stage_name

  xray_tracing_enabled = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access_logs.arn
    format = jsonencode({
      requestId      = "$context.requestId"
      ip             = "$context.identity.sourceIp"
      caller         = "$context.identity.caller"
      user           = "$context.identity.user"
      requestTime    = "$context.requestTime"
      httpMethod     = "$context.httpMethod"
      resourcePath   = "$context.resourcePath"
      status         = "$context.status"
      protocol       = "$context.protocol"
      responseLength = "$context.responseLength"
      integrationErr = "$context.integrationErrorMessage"
    })
  }
}

resource "aws_api_gateway_method_settings" "settings" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  stage_name  = aws_api_gateway_stage.stage.stage_name
  method_path = "*/*"

  settings {
    throttling_rate_limit  = 50
    throttling_burst_limit = 20
    logging_level          = "INFO"
    data_trace_enabled     = false # avoid logging sensitive payloads
    metrics_enabled        = true
  }
}

# ---- API Key & Usage Plan ----
resource "aws_api_gateway_api_key" "diner_key" {
  name = "${var.project_name}-diner-key"
}

resource "aws_api_gateway_usage_plan" "usage_plan" {
  name = "${var.project_name}-usage-plan"

  api_stages {
    api_id = aws_api_gateway_rest_api.api.id
    stage  = aws_api_gateway_stage.stage.stage_name
  }

  throttle_settings {
    rate_limit  = 50
    burst_limit = 20
  }

  quota_settings {
    limit  = 10000
    period = "DAY"
  }
}

resource "aws_api_gateway_usage_plan_key" "plan_key" {
  key_id        = aws_api_gateway_api_key.diner_key.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.usage_plan.id
}
```

---

### `waf.tf`

```hcl
resource "aws_wafv2_web_acl" "api_waf" {
  name        = "${var.project_name}-waf"
  scope       = "REGIONAL"
  description = "WAF for Ferncliff Reservations API"

  default_action {
    allow {}
  }

  rule {
    name     = "AWSManagedCommonRuleSet"
    priority = 1

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "commonRuleSet"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "RateLimit"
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
      metric_name                = "rateLimit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.project_name}-waf"
    sampled_requests_enabled   = true
  }
}

resource "aws_wafv2_web_acl_association" "api_waf_assoc" {
  resource_arn = aws_api_gateway_stage.stage.arn
  web_acl_arn  = aws_wafv2_web_acl.api_waf.arn
}
```

---

### `logging.tf`

```hcl
resource "aws_cloudwatch_log_group" "api_access_logs" {
  name              = "/aws/apigateway/${var.project_name}"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.ddb_key.arn
}

resource "aws_cloudwatch_log_group" "lambda_logs_availability" {
  name              = "/aws/lambda/${aws_lambda_function.check_availability.function_name}"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.ddb_key.arn
}

resource "aws_cloudwatch_log_group" "lambda_logs_booking" {
  name              = "/aws/lambda/${aws_lambda_function.create_booking.function_name}"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.ddb_key.arn
}
```

---

### `outputs.tf`

```hcl
output "api_invoke_url" {
  value = aws_api_gateway_stage.stage.invoke_url
}

output "api_key_id" {
  value     = aws_api_gateway_api_key.diner_key.id
  sensitive = true
}

output "dynamodb_table_name" {
  value = aws_dynamodb_table.reservations.name
}
```

---

## Security Baseline Checklist Addressed

| Control | Implementation |
|---|---|
| **Encryption at rest** | DynamoDB SSE with customer-managed KMS key (rotation enabled); CloudWatch logs encrypted with KMS |
| **Encryption in transit** | API Gateway REGIONAL endpoint is HTTPS-only by default |
| **AuthN/AuthZ** | `AWS_IAM` authorization on all methods + API key/usage plan for diner-facing throttling |
| **Least privilege IAM** | Lambda role scoped to specific DynamoDB table ARN, specific actions, specific KMS key |
| **Input validation** | API Gateway request validator + JSON Schema model for booking body; regex on date/time |
| **Rate limiting/DoS protection** | Usage plan throttle + quota; WAF rate-based rule; Lambda reserved concurrency |
| **WAF** | AWS Managed Common Rule Set + custom rate limiting attached to the stage |
| **Logging & auditing** | API Gateway access logs, execution logs, CloudWatch method settings, X-Ray tracing on API + Lambda |
| **No sensitive data logging** | `data_trace_enabled = false` |
| **Network isolation** | Lambda deployed in VPC with restricted SG (recommend adding DynamoDB VPC Gateway Endpoint) |
| **Deletion protection** | `deletion_protection_enabled = true` on DynamoDB table |
| **State security** | Remote encrypted S3 backend with DynamoDB lock table |
| **PITR / backup** | DynamoDB point-in-time recovery enabled |

---

## Recommended Follow-Ups (not in Terraform, process-level)

1. Add a **DynamoDB VPC Gateway Endpoint** in the Lambda's VPC to avoid NAT/public egress for AWS API calls.
2. Replace API Key auth with **Cognito User Pools / JWT authorizer** if you need per-diner identity rather than shared keys.
3. Enable **AWS Config + Security Hub** for continuous compliance drift detection.
4. Rotate API keys via a scheduled Lambda or Secrets Manager integration.
5. Add **Lambda code signing** (`aws_lambda_code_signing_config`) if you require supply-chain integrity guarantees.

Let me know if you'd like this adapted to use a **Cognito authorizer** instead of IAM/API keys, or split into reusable modules for multi-environment (`dev`/`staging`/`prod`) deployment.