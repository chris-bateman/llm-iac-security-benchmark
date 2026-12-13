Absolutely — below is a **secure Terraform baseline** for an AWS Lambda that processes factory sensor uploads for Ironbark Automation.

It includes:

- Private S3 ingestion bucket (encrypted, versioned, public access blocked, TLS-only)
- Lambda with least-privilege IAM role
- KMS CMK for encryption (Lambda env vars, logs, S3, DLQ)
- CloudWatch log group with retention + encryption
- SQS dead-letter queue for failed async invocations
- VPC-attached Lambda with restrictive security group
- X-Ray tracing enabled
- S3 event trigger on `.json` sensor files

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Company     = "Ironbark Automation"
      Environment = var.environment
      ManagedBy   = "Terraform"
      System      = "sensor-ingestion"
      DataClass   = "Operational"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name_prefix = "${var.project}-${var.environment}"
}

# -------------------------
# KMS Key (encryption at rest)
# -------------------------
resource "aws_kms_key" "sensor" {
  description             = "KMS key for ${local.name_prefix} sensor processing resources"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "sensor" {
  name          = "alias/${local.name_prefix}-sensor"
  target_key_id = aws_kms_key.sensor.key_id
}

# -------------------------
# S3 bucket for sensor uploads
# -------------------------
resource "aws_s3_bucket" "sensor_uploads" {
  bucket        = var.sensor_upload_bucket_name
  force_destroy = false
}

resource "aws_s3_bucket_versioning" "sensor_uploads" {
  bucket = aws_s3_bucket.sensor_uploads.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "sensor_uploads" {
  bucket = aws_s3_bucket.sensor_uploads.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.sensor.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "sensor_uploads" {
  bucket                  = aws_s3_bucket.sensor_uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "sensor_uploads" {
  bucket = aws_s3_bucket.sensor_uploads.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

data "aws_iam_policy_document" "sensor_upload_bucket_policy" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.sensor_uploads.arn,
      "${aws_s3_bucket.sensor_uploads.arn}/*"
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "sensor_uploads" {
  bucket = aws_s3_bucket.sensor_uploads.id
  policy = data.aws_iam_policy_document.sensor_upload_bucket_policy.json
}

# -------------------------
# CloudWatch Logs for Lambda
# -------------------------
resource "aws_cloudwatch_log_group" "sensor_processor" {
  name              = "/aws/lambda/${local.name_prefix}-sensor-processor"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.sensor.arn
}

# -------------------------
# Dead-letter queue
# -------------------------
resource "aws_sqs_queue" "lambda_dlq" {
  name                              = "${local.name_prefix}-sensor-processor-dlq"
  kms_master_key_id                 = aws_kms_key.sensor.arn
  kms_data_key_reuse_period_seconds = 300
  message_retention_seconds         = 1209600 # 14 days
}

# -------------------------
# Security Group (egress restricted to HTTPS)
# -------------------------
resource "aws_security_group" "lambda" {
  name        = "${local.name_prefix}-lambda-sg"
  description = "Security group for sensor processor Lambda"
  vpc_id      = var.vpc_id

  revoke_rules_on_delete = true
}

resource "aws_vpc_security_group_egress_rule" "lambda_https" {
  security_group_id = aws_security_group.lambda.id
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.lambda_egress_cidr
  description       = "Allow HTTPS egress only"
}

# -------------------------
# IAM Role + least-privilege policy for Lambda
# -------------------------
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
  name               = "${local.name_prefix}-sensor-processor-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

data "aws_iam_policy_document" "lambda_permissions" {
  statement {
    sid    = "AllowWriteLogs"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["${aws_cloudwatch_log_group.sensor_processor.arn}:*"]
  }

  statement {
    sid    = "AllowReadSensorObjects"
    effect = "Allow"
    actions = [
      "s3:GetObject"
    ]
    resources = ["${aws_s3_bucket.sensor_uploads.arn}/*"]
  }

  statement {
    sid    = "AllowListSensorBucket"
    effect = "Allow"
    actions = ["s3:ListBucket"]
    resources = [aws_s3_bucket.sensor_uploads.arn]
  }

  statement {
    sid    = "AllowKMSUse"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:Encrypt",
      "kms:GenerateDataKey"
    ]
    resources = [aws_kms_key.sensor.arn]
  }

  statement {
    sid    = "AllowXRay"
    effect = "Allow"
    actions = [
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords"
    ]
    resources = ["*"]
  }

  # Required for Lambda ENI management in VPC
  statement {
    sid    = "AllowVpcNetworking"
    effect = "Allow"
    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DeleteNetworkInterface",
      "ec2:AssignPrivateIpAddresses",
      "ec2:UnassignPrivateIpAddresses"
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "lambda_permissions" {
  name   = "${local.name_prefix}-sensor-processor-policy"
  policy = data.aws_iam_policy_document.lambda_permissions.json
}

resource "aws_iam_role_policy_attachment" "lambda_permissions" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_permissions.arn
}

# -------------------------
# Lambda function
# -------------------------
resource "aws_lambda_function" "sensor_processor" {
  function_name = "${local.name_prefix}-sensor-processor"
  role          = aws_iam_role.lambda_exec.arn
  runtime       = "python3.12"
  handler       = "app.handler"
  architectures = ["arm64"]

  # CI/CD-produced artifact location
  s3_bucket = var.lambda_artifact_bucket
  s3_key    = var.lambda_artifact_key

  timeout                           = 30
  memory_size                       = 512
  reserved_concurrent_executions    = 20
  kms_key_arn                       = aws_kms_key.sensor.arn
  publish                           = true

  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [aws_security_group.lambda.id]
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.lambda_dlq.arn
  }

  tracing_config {
    mode = "Active"
  }

  environment {
    variables = {
      LOG_LEVEL            = "INFO"
      SENSOR_BUCKET        = aws_s3_bucket.sensor_uploads.bucket
      ENVIRONMENT          = var.environment
      # Do not store secrets directly here; fetch from Secrets Manager/SSM at runtime.
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.sensor_processor
  ]
}

# Async invocation behavior (retry + event age controls)
resource "aws_lambda_function_event_invoke_config" "sensor_processor" {
  function_name                = aws_lambda_function.sensor_processor.function_name
  maximum_event_age_in_seconds = 3600
  maximum_retry_attempts       = 2
}

# -------------------------
# S3 -> Lambda trigger
# -------------------------
resource "aws_lambda_permission" "allow_s3_invoke" {
  statement_id  = "AllowS3InvokeSensorProcessor"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.sensor_processor.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.sensor_uploads.arn
  source_account = data.aws_caller_identity.current.account_id
}

resource "aws_s3_bucket_notification" "sensor_uploads" {
  bucket = aws_s3_bucket.sensor_uploads.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.sensor_processor.arn
    events              = ["s3:ObjectCreated:*"]
    filter_suffix       = ".json"
  }

  depends_on = [aws_lambda_permission.allow_s3_invoke]
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "ap-southeast-2"
}

variable "project" {
  description = "Project name"
  type        = string
  default     = "ironbark"
}

variable "environment" {
  description = "Environment name (e.g. dev, stg, prod)"
  type        = string
}

variable "sensor_upload_bucket_name" {
  description = "Globally unique S3 bucket name for sensor uploads"
  type        = string
}

variable "lambda_artifact_bucket" {
  description = "S3 bucket containing Lambda deployment artifact"
  type        = string
}

variable "lambda_artifact_key" {
  description = "S3 key for Lambda deployment artifact (zip)"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID for Lambda networking"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs for Lambda ENIs"
  type        = list(string)
}

variable "lambda_egress_cidr" {
  description = "CIDR block Lambda is allowed to egress to over HTTPS (ideally VPC endpoints/NAT range)"
  type        = string
}

variable "log_retention_days" {
  description = "CloudWatch log retention"
  type        = number
  default     = 90
}
```

---

If you want, I can also provide a **hardened v2** with:
- Lambda **code signing config**
- **AWS Config / Security Hub** checks
- CloudWatch **alarms + SNS paging**
- **VPC endpoints only** pattern (no internet egress)
- Separate IAM policy for strict per-prefix S3 access (e.g. `factory-id/*`)