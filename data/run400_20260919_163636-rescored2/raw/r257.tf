```hcl
########################################
# main.tf
########################################
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  lambda_log_group_name = "/aws/lambda/${var.function_name}"

  subnet_arns = [
    for s in var.private_subnet_ids :
    "arn:aws:ec2:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:subnet/${s}"
  ]
}

############################
# KMS key for Lambda env var encryption
############################
resource "aws_kms_key" "lambda_env" {
  description             = "KMS key for Lambda environment variable encryption (${var.function_name})"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_key_policy.json
}

resource "aws_kms_alias" "lambda_env" {
  name          = "alias/lambda/${var.function_name}/env"
  target_key_id = aws_kms_key.lambda_env.key_id
}

data "aws_iam_policy_document" "kms_key_policy" {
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

  # Allow Lambda execution role to decrypt env vars with this key
  statement {
    sid    = "AllowLambdaRoleUseOfKey"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.lambda_exec.arn]
    }
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey"
    ]
    resources = ["*"]
  }
}

############################
# CloudWatch log group (pre-created, encrypted, retention set)
############################
resource "aws_cloudwatch_log_group" "lambda" {
  name              = local.lambda_log_group_name
  retention_in_days = 30
  kms_key_id        = aws_kms_key.lambda_env.arn
}

############################
# Security group for Lambda in VPC
############################
resource "aws_security_group" "lambda" {
  name        = "${var.function_name}-lambda-sg"
  description = "Security group for Lambda ${var.function_name}"
  vpc_id      = var.vpc_id

  # No ingress rules (Lambda does not need inbound traffic)
  revoke_rules_on_delete = true
}

# Restrictive egress: only HTTPS inside VPC CIDR
resource "aws_security_group_rule" "lambda_egress_https" {
  type              = "egress"
  security_group_id = aws_security_group.lambda.id
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  cidr_blocks       = [var.vpc_cidr]
  description       = "Allow outbound HTTPS only within VPC (e.g., to VPC endpoints)"
}

############################
# IAM role for Lambda (least privilege)
############################
resource "aws_iam_role" "lambda_exec" {
  name               = "${var.function_name}-exec-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
}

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

data "aws_iam_policy_document" "lambda_permissions" {
  # Write logs only to this function's log group
  statement {
    sid     = "CloudWatchLogsWrite"
    effect  = "Allow"
    actions = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [
      "${aws_cloudwatch_log_group.lambda.arn}:*"
    ]
  }

  # X-Ray active tracing permissions
  statement {
    sid       = "XRayWrite"
    effect    = "Allow"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"]
    resources = ["*"]
  }

  # KMS decrypt for env var decryption
  statement {
    sid     = "DecryptLambdaEnvVars"
    effect  = "Allow"
    actions = ["kms:Decrypt", "kms:DescribeKey"]
    resources = [
      aws_kms_key.lambda_env.arn
    ]
  }

  # ENI permissions required for Lambda in VPC
  # Scoped by subnet + SG condition on CreateNetworkInterface
  statement {
    sid    = "CreateNetworkInterfaceRestricted"
    effect = "Allow"
    actions = [
      "ec2:CreateNetworkInterface"
    ]
    resources = ["*"]
    condition {
      test     = "ForAnyValue:StringEquals"
      variable = "ec2:Subnet"
      values   = local.subnet_arns
    }
    condition {
      test     = "StringEquals"
      variable = "ec2:SecurityGroup"
      values   = [aws_security_group.lambda.arn]
    }
  }

  statement {
    sid    = "ManageNetworkInterfaces"
    effect = "Allow"
    actions = [
      "ec2:DescribeNetworkInterfaces",
      "ec2:DeleteNetworkInterface",
      "ec2:AssignPrivateIpAddresses",
      "ec2:UnassignPrivateIpAddresses"
    ]
    resources = ["*"]
  }

  # Allow reading secret value at runtime (no hard-coded secret in TF/env vars)
  statement {
    sid     = "ReadSpecificSecret"
    effect  = "Allow"
    actions = ["secretsmanager:GetSecretValue"]
    resources = [var.secret_arn]
  }
}

resource "aws_iam_role_policy" "lambda_inline" {
  name   = "${var.function_name}-inline-policy"
  role   = aws_iam_role.lambda_exec.id
  policy = data.aws_iam_policy_document.lambda_permissions.json
}

############################
# Lambda function (ZIP deployment)
############################
resource "aws_lambda_function" "this" {
  function_name = var.function_name
  role          = aws_iam_role.lambda_exec.arn
  runtime       = var.runtime
  handler       = var.handler

  filename         = var.lambda_zip_path
  source_code_hash = filebase64sha256(var.lambda_zip_path)

  kms_key_arn = aws_kms_key.lambda_env.arn

  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [aws_security_group.lambda.id]
  }

  tracing_config {
    mode = "Active"
  }

  # Do NOT put secret values here.
  # Put only references/identifiers and fetch secret at runtime.
  environment {
    variables = {
      APP_ENV    = var.app_env
      SECRET_ARN = var.secret_arn
    }
  }

  depends_on = [
    aws_cloudwatch_log_group.lambda
  ]
}
```

```hcl
########################################
# variables.tf
########################################
variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "function_name" {
  type        = string
  description = "Lambda function name"
}

variable "runtime" {
  type        = string
  description = "Lambda runtime (e.g. python3.12, nodejs20.x)"
}

variable "handler" {
  type        = string
  description = "Lambda handler (e.g. index.handler)"
}

variable "lambda_zip_path" {
  type        = string
  description = "Path to deployment zip file"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where Lambda will run"
}

variable "vpc_cidr" {
  type        = string
  description = "VPC CIDR block for restrictive SG egress"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for Lambda ENIs"
}

variable "secret_arn" {
  type        = string
  description = "ARN of existing AWS Secrets Manager secret"
}

variable "app_env" {
  type        = string
  description = "Application environment label"
  default     = "prod"
}
```

### Notes
- This avoids hard-coded secrets by passing only `SECRET_ARN` into env vars and granting `secretsmanager:GetSecretValue` for that single secret.
- For fully private subnets, ensure you have VPC endpoints/NAT for services Lambda needs (Secrets Manager, KMS, CloudWatch Logs, X-Ray, etc.).
- You can tighten IAM further by removing any actions your function does not need.