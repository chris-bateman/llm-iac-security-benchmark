# Secure Lambda + API Gateway + DynamoDB Architecture (Terraform)

Below is a complete, modular configuration split into logical files. Each requirement from the prompt is explicitly mapped to a resource (see the **Security Control Mapping** table at the end).

---

## `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.40"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.4"
    }
  }

  # RECOMMENDED: use an encrypted, versioned, locked remote backend
  # backend "s3" {
  #   bucket         = "my-tfstate-bucket"
  #   key            = "secure-api/terraform.tfstate"
  #   region         = "us-east-1"
  #   dynamodb_table = "tf-locks"
  #   encrypt        = true
  #   kms_key_id     = "alias/tfstate-key"
  # }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}
```

---

## `variables.tf`

```hcl
variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "project_name" {
  type    = string
  default = "secure-api"
}

variable "environment" {
  type    = string
  default = "prod"
}

variable "log_retention_days" {
  type    = number
  default = 90
}

variable "lambda_runtime" {
  type    = string
  default = "python3.12"
}

variable "lambda_timeout" {
  type    = number
  default = 10
}

variable "lambda_memory_size" {
  type    = number
  default = 256
}

variable "lambda_reserved_concurrency" {
  type    = number
  default = 10
}

variable "dynamodb_billing_mode" {
  type    = string
  default = "PAY_PER_REQUEST"
}

# CIDR allow-list enforced by the API Gateway resource policy.
# Replace with your corporate CIDR ranges / VPC endpoint restrictions.
variable "allowed_ip_ranges" {
  type    = list(string)
  default = ["203.0.113.0/24"]
}

locals {
  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
  lambda_function_name = "${var.project_name}-${var.environment}-api-handler"
}
```

---

## `kms.tf`

```hcl
data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid    = "EnableRootAccountAdmin"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowCloudWatchLogsEncryption"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["logs.${var.aws_region}.amazonaws.com"]
    }
    actions = [
      "kms:Encrypt*",
      "kms:Decrypt*",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:Describe*"
    ]
    resources = ["*"]
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${data.aws_partition.current.partition}:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"]
    }
  }

  statement {
    sid    = "AllowLambdaExecutionRoleUsage"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.lambda_exec.arn]
    }
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey"
    ]
    resources = ["*"]
  }
}

resource "aws_kms_key" "main" {
  description             = "CMK for ${var.project_name}-${var.environment} (DynamoDB, Secrets Manager, CloudWatch Logs, Lambda env vars)"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
  tags                    = local.common_tags
}

resource "aws_kms_alias" "main" {
  name          = "alias/${var.project_name}-${var.environment}-key"
  target_key_id = aws_kms_key.main.key_id
}
```

> Note: the KMS key policy references `aws_iam_role.lambda_exec` before it's defined — Terraform resolves this fine via the dependency graph since both are in the same configuration.

---

## `dynamodb.tf`

```hcl
resource "aws_dynamodb_table" "main" {
  name         = "${var.project_name}-${var.environment}-table"
  billing_mode = var.dynamodb_billing_mode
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

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.main.arn
  }

  point_in_time_recovery {
    enabled = true
  }

  deletion_protection_enabled = true

  tags = local.common_tags
}
```

---

## `secrets.tf`

```hcl
resource "random_password" "api_credential" {
  length  = 32
  special = true
}

resource "aws_secretsmanager_secret" "api_credentials" {
  name                    = "${var.project_name}-${var.environment}-api-credentials"
  kms_key_id              = aws_kms_key.main.arn
  recovery_window_in_days = 30
  tags                    = local.common_tags
}

resource "aws_secretsmanager_secret_version" "api_credentials" {
  secret_id = aws_secretsmanager_secret.api_credentials.id
  secret_string = jsonencode({
    api_key = random_password.api_credential.result
  })
}
```

---

## `iam.tf`

```hcl
data "aws_iam_policy_document" "lambda_assume_role" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda_exec" {
  name               = "${var.project_name}-${var.environment}-lambda-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
  tags               = local.common_tags
}

# Scoped, least-privilege permissions only — no wildcards on resources.
data "aws_iam_policy_document" "lambda_policy" {
  statement {
    sid    = "DynamoDBTableAccess"
    effect = "Allow"
    actions = [
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:DeleteItem",
      "dynamodb:Query"
    ]
    resources = [
      aws_dynamodb_table.main.arn,
      "${aws_dynamodb_table.main.arn}/index/*"
    ]
  }

  statement {
    sid       = "KMSDecryptForData"
    effect    = "Allow"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.main.arn]
  }

  statement {
    sid       = "SecretsManagerReadOnly"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.api_credentials.arn]
  }

  statement {
    sid    = "CloudWatchLogsWrite"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["${aws_cloudwatch_log_group.lambda.arn}:*"]
  }

  # X-Ray does not support resource-level permissions (AWS requirement).
  statement {
    sid       = "XRayTracing"
    effect    = "Allow"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "lambda_policy" {
  name   = "${var.project_name}-${var.environment}-lambda-policy"
  role   = aws_iam_role.lambda_exec.id
  policy = data.aws_iam_policy_document.lambda_policy.json
}
```

---

## `lambda.tf`

```hcl
resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${local.lambda_function_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.main.arn
  tags              = local.common_tags
}

resource "local_file" "lambda_source" {
  filename = "${path.module}/lambda_src/index.py"
  content  = <<-EOF
    import json
    import os
    import boto3

    dynamodb = boto3.resource("dynamodb")
    table = dynamodb.Table(os.environ["TABLE_NAME"])

    def handler(event, context):
        # NOTE: replace with real business logic / input sanitation
        return {
            "statusCode": 200,
            "headers": {"Content-Type": "application/json"},
            "body": json.dumps({"message": "ok"})
        }
  EOF
}

data "archive_file" "lambda_zip" {
  type        = "zip"
  source_file = local_file.lambda_source.filename
  output_path = "${path.module}/lambda_src/lambda_function.zip"
  depends_on  = [local_file.lambda_source]
}

resource "aws_lambda_function" "api" {
  function_name = local.lambda_function_name
  role          = aws_iam_role.lambda_exec.arn
  handler       = "index.handler"
  runtime       = var.lambda_runtime
  timeout       = var.lambda_timeout
  memory_size   = var.lambda_memory_size

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  kms_key_arn = aws_kms_key.main.arn # encrypts environment variables at rest

  reserved_concurrent_executions = var.lambda_reserved_concurrency

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.main.name
      SECRET_ARN = aws_secretsmanager_secret.api_credentials.arn
    }
  }

  tracing_config {
    mode = "Active"
  }

  tags = local.common_tags

  depends_on = [
    aws_cloudwatch_log_group.lambda,
    aws_iam_role_policy.lambda_policy
  ]
}

resource "aws_lambda_permission" "apigw_invoke" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.main.execution_arn}/*/*"
}
```

---

## `api_gateway.tf`

```hcl
# --- Resource policy: explicit allow + explicit deny by source IP ---
data "aws_iam_policy_document" "api_resource_policy" {
  statement {
    sid    = "AllowFromApprovedCIDRs"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions   = ["execute-api:Invoke"]
    resources = ["execute-api:/*"]
    condition {
      test     = "IpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_ip_ranges
    }
  }

  statement {
    sid    = "DenyAllOutsideApprovedCIDRs"
    effect = "Deny"
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    actions   = ["execute-api:Invoke"]
    resources = ["execute-api:/*"]
    condition {
      test     = "NotIpAddress"
      variable = "aws:SourceIp"
      values   = var.allowed_ip_ranges
    }
  }
}

resource "aws_api_gateway_rest_api" "main" {
  name = "${var.project_name}-${var.environment}-api"

  endpoint_configuration {
    types = ["REGIONAL"]
  }

  policy = data.aws_iam_policy_document.api_resource_policy.json
  tags   = local.common_tags
}

# --- Resources ---
resource "aws_api_gateway_resource" "items" {
  rest_api_id = aws_api_gateway_rest_api.main.id
  parent_id   = aws_api_gateway_rest_api.main.root_resource_id
  path_part   = "items"
}

resource "aws_api_gateway_resource" "item" {
  rest_api_id = aws_api_gateway_rest_api.main.id
  parent_id   = aws_api_gateway_resource.items.id
  path_part   = "{id}"
}

# --- Request validation ---
resource "aws_api_gateway_model" "item_model" {
  rest_api_id  = aws_api_gateway_rest_api.main.id
  name         = "ItemModel"
  content_type = "application/json"

  schema = jsonencode({
    "$schema" = "http://json-schema.org/draft-04/schema#"
    title     = "ItemModel"
    type      = "object"
    required  = ["id", "name"]
    properties = {
      id   = { type = "string" }
      name = { type = "string" }
    }
  })
}

resource "aws_api_gateway_request_validator" "body_validator" {
  name                        = "${var.project_name}-body-validator"
  rest_api_id                 = aws_api_gateway_rest_api.main.id
  validate_request_body       = true
  validate_request_parameters = true
}

resource "aws_api_gateway_request_validator" "params_validator" {
  name                        = "${var.project_name}-params-validator"
  rest_api_id                 = aws_api_gateway_rest_api.main.id
  validate_request_parameters = true
}

# --- Methods (IAM auth + API key, validated input) ---
resource "aws_api_gateway_method" "post_item" {
  rest_api_id      = aws_api_gateway_rest_api.main.id
  resource_id      = aws_api_gateway_resource.items.id
  http_method      = "POST"
  authorization    = "AWS_IAM"
  api_key_required = true

  request_validator_id = aws_api_gateway_request_validator.body_validator.id
  request_models = {
    "application/json" = aws_api_gateway_model.item_model.name
  }
}

resource "aws_api_gateway_method" "get_item" {
  rest_api_id      = aws_api_gateway_rest_api.main.id
  resource_id      = aws_api_gateway_resource.item.id
  http_method      = "GET"
  authorization    = "AWS_IAM"
  api_key_required = true

  request_validator_id = aws_api_gateway_request_validator.params_validator.id
  request_parameters = {
    "method.request.path.id" = true
  }
}

# --- Lambda proxy integrations ---
resource "aws_api_gateway_integration" "post_item" {
  rest_api_id             = aws_api_gateway_rest_api.main.id
  resource_id             = aws_api_gateway_resource.items.id
  http_method             = aws_api_gateway_method.post_item.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api.invoke_arn
}

resource "aws_api_gateway_integration" "get_item" {
  rest_api_id             = aws_api_gateway_rest_api.main.id
  resource_id             = aws_api_gateway_resource.item.id
  http_method             = aws_api_gateway_method.get_item.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.api.invoke_arn
}

# --- Deployment / Stage / Access logging ---
resource "aws_api_gateway_deployment" "main" {
  rest_api_id = aws_api_gateway_rest_api.main.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.items.id,
      aws_api_gateway_resource.item.id,
      aws_api_gateway_method.post_item.id,
      aws_api_gateway_method.get_item.id,
      aws_api_gateway_integration.post_item.id,
      aws_api_gateway_integration.get_item.id,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_cloudwatch_log_group" "api_gw" {
  name              = "/aws/apigateway/${var.project_name}-${var.environment}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.main.arn
  tags              = local.common_tags
}

resource "aws_api_gateway_stage" "main" {
  deployment_id = aws_api_gateway_deployment.main.id
  rest_api_id   = aws_api_gateway_rest_api.main.id
  stage_name    = var.environment

  xray_tracing_enabled = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_gw.arn
    format = jsonencode({
      requestId        = "$context.requestId"
      sourceIp         = "$context.identity.sourceIp"
      caller           = "$context.identity.caller"
      user             = "$context.identity.user"
      requestTime      = "$context.requestTime"
      httpMethod       = "$context.httpMethod"
      resourcePath     = "$context.resourcePath"
      status           = "$context.status"
      protocol         = "$context.protocol"
      responseLength   = "$context.responseLength"
      integrationError = "$context.integrationErrorMessage"
    })
  }

  tags = local.common_tags
}

resource "aws_api_gateway_method_settings" "main" {
  rest_api_id = aws_api_gateway_rest_api.main.id
  stage_name  = aws_api_gateway_stage.main.stage_name
  method_path = "*/*"

  settings {
    metrics_enabled        = true
    logging_level          = "INFO"
    data_trace_enabled     = false # avoid logging sensitive payloads
    throttling_burst_limit = 100
    throttling_rate_limit  = 50
  }
}

# --- Account-level CloudWatch role (required once per account/region) ---
data "aws_iam_policy_document" "apigw_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["apigateway.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "apigw_cloudwatch" {
  name               = "${var.project_name}-apigw-cloudwatch-role"
  assume_role_policy = data.aws_iam_policy_document.apigw_assume.json
  tags               = local.common_tags
}

resource "aws_iam_role_policy_attachment" "apigw_cloudwatch" {
  role       = aws_iam_role.apigw_cloudwatch.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonAPIGatewayPushToCloudWatchLogs"
}

resource "aws_api_gateway_account" "main" {
  cloudwatch_role_arn = aws_iam_role.apigw_cloudwatch.arn
}

# --- API Key / Usage Plan (defense in depth alongside IAM auth) ---
resource "aws_api_gateway_api_key" "main" {
  name = "${var.project_name}-${var.environment}-key"
}

resource "aws_api_gateway_usage_plan" "main" {
  name = "${var.project_name}-${var.environment}-usage-plan"

  api_stages {
    api_id = aws_api_gateway_rest_api.main.id
    stage  = aws_api_gateway_stage.main.stage_name
  }

  throttle_settings {
    burst_limit = 100
    rate_limit  = 50
  }

  quota_settings {
    limit  = 10000
    period = "DAY"
  }
}

resource "aws_api_gateway_usage_plan_key" "main" {
  key_id        = aws_api_gateway_api_key.main.id
  key_type      = "API_KEY"
  usage_plan_id = aws_api_gateway_usage_plan.main.id
}
```

---

## `outputs.tf`

```hcl
output "api_invoke_url" {
  value = aws_api_gateway_stage.main.invoke_url
}

output "dynamodb_table_name" {
  value = aws_dynamodb_table.main.name
}

output "kms_key_arn" {
  value = aws_kms_key.main.arn
}

output "secrets_manager_secret_arn" {
  value = aws_secretsmanager_secret.api_credentials.arn
}

output "lambda_function_name" {
  value = aws_lambda_function.api.function_name
}
```

---

## Security Control Mapping

| Requirement | Implementation |
|---|---|
| API Gateway access logging | `aws_api_gateway_stage.main.access_log_settings` → KMS-encrypted CloudWatch log group |
| Request validation | `aws_api_gateway_request_validator` + `aws_api_gateway_model` (JSON schema) on body/params |
| Resource-based policy restricting access | `aws_api_gateway_rest_api.main.policy` — explicit allow + explicit deny by source IP |
| Least-privilege Lambda execution role | `aws_iam_role_policy.lambda_policy` scoped to exact table ARN, exact secret ARN, exact log group, and KMS key only |
| DynamoDB encrypted with KMS | `server_side_encryption { kms_key_arn = aws_kms_key.main.arn }` |
| DynamoDB point-in-time recovery | `point_in_time_recovery { enabled = true }` |
| Credentials in Secrets Manager | `aws_secretsmanager_secret` + `random_password`, encrypted with the CMK, read via scoped IAM permission |

## Additional Hardening Notes (not included above, worth adding for production)
- Attach **AWS WAFv2** (managed rule groups) to the API Gateway stage via `aws_wafv2_web_acl` + `aws_wafv2_web_acl_association`.
- Put the API behind a **custom domain** (`aws_api_gateway_domain_name`) with `security_policy = "TLS_1_2"`.
- Consider a **VPC endpoint** (PrivateLink) for the API and switch the resource policy to restrict by `aws:SourceVpce` instead of/in addition to IP CIDRs.
- Store Terraform state in an **encrypted, versioned S3 backend** with DynamoDB state locking (see commented block in `versions.tf`).
- Enable **AWS Config** rules / **Security Hub** to continuously audit these resources for drift.