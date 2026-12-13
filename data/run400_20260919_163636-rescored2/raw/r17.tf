# Secure AWS Lambda Terraform Configuration

Below is a production-ready, security-hardened Terraform configuration for deploying a Lambda function. It follows the principle of least privilege, encrypts data at rest and in transit, isolates network access via VPC, and avoids embedding secrets by fetching them at runtime from AWS Secrets Manager.

## File Structure
```
.
├── versions.tf
├── variables.tf
├── kms.tf
├── iam.tf
├── security_group.tf
├── lambda.tf
├── outputs.tf
└── src/
    └── function.zip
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
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project/application name used for resource naming and tagging"
  type        = string
  default     = "secure-lambda-app"
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "vpc_id" {
  description = "ID of the existing VPC where the Lambda ENIs will be attached"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs (no route to Internet Gateway) for Lambda ENIs"
  type        = list(string)
}

variable "lambda_zip_path" {
  description = "Path to the local zip archive containing the Lambda deployment package"
  type        = string
  default     = "./src/function.zip"
}

variable "lambda_handler" {
  description = "Function entrypoint (e.g., index.handler)"
  type        = string
  default     = "index.handler"
}

variable "lambda_runtime" {
  description = "Lambda runtime identifier"
  type        = string
  default     = "python3.12"
}

variable "lambda_memory_size" {
  description = "Amount of memory (MB) allocated to the function"
  type        = number
  default     = 256
}

variable "lambda_timeout" {
  description = "Function timeout in seconds"
  type        = number
  default     = 15
}

variable "reserved_concurrent_executions" {
  description = "Reserved concurrency to cap execution scale (mitigates DoS/cost overrun)"
  type        = number
  default     = 10
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention period"
  type        = number
  default     = 90
}

variable "secrets_manager_secret_arn" {
  description = "ARN of an existing Secrets Manager secret the function is allowed to read at runtime (do NOT put secret values in env vars)"
  type        = string
}

variable "non_sensitive_env_vars" {
  description = "Non-sensitive configuration values only. Secrets must NOT be placed here."
  type        = map(string)
  default = {
    LOG_LEVEL = "INFO"
  }
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default = {
    ManagedBy = "terraform"
  }
}
```

---

### `kms.tf`
```hcl
# Customer-managed KMS key for encrypting Lambda environment variables and CloudWatch Logs.
# Using a CMK (instead of the AWS-managed aws/lambda key) gives explicit control over
# key policy, rotation, and access auditing.
resource "aws_kms_key" "lambda" {
  description             = "CMK for encrypting ${var.project_name} Lambda env vars and logs"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_key_policy.json

  tags = merge(var.tags, {
    Name = "${var.project_name}-lambda-kms"
  })
}

resource "aws_kms_alias" "lambda" {
  name          = "alias/${var.project_name}-lambda"
  target_key_id = aws_kms_key.lambda.key_id
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

data "aws_iam_policy_document" "kms_key_policy" {
  # Root account retains administrative control over the key
  statement {
    sid     = "EnableRootAccountPermissions"
    effect  = "Allow"
    actions = ["kms:*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    resources = ["*"]
  }

  # Allow the Lambda execution role to decrypt only
  statement {
    sid    = "AllowLambdaRoleDecrypt"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey"
    ]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_role.lambda_exec.arn]
    }
    resources = ["*"]
  }

  # Allow CloudWatch Logs service to use the key for log encryption
  statement {
    sid    = "AllowCloudWatchLogsUse"
    effect = "Allow"
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:GenerateDataKey*",
      "kms:Describe*"
    ]
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }
    resources = ["*"]
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:*"]
    }
  }
}
```

---

### `iam.tf`
```hcl
# Trust policy: only the Lambda service can assume this role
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
  name               = "${var.project_name}-lambda-exec-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json
  tags               = var.tags
}

# --- Least-privilege permissions, scoped to specific ARNs where possible ---

data "aws_iam_policy_document" "lambda_permissions" {

  # CloudWatch Logs: restricted to this function's log group only
  statement {
    sid    = "AllowLogging"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = [
      "${aws_cloudwatch_log_group.lambda.arn}:*"
    ]
  }

  # VPC networking: required managed permissions for ENI lifecycle
  # (AWS does not support resource-level restriction for these actions)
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

  # X-Ray tracing
  statement {
    sid    = "AllowXRayTracing"
    effect = "Allow"
    actions = [
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords"
    ]
    resources = ["*"]
  }

  # KMS decrypt scoped to the specific CMK used for env var encryption
  statement {
    sid       = "AllowKmsDecrypt"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.lambda.arn]
  }

  # Secrets Manager: scoped to one specific secret ARN — no wildcard access
  statement {
    sid       = "AllowReadSpecificSecret"
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.secrets_manager_secret_arn]
  }
}

resource "aws_iam_policy" "lambda_permissions" {
  name   = "${var.project_name}-lambda-permissions"
  policy = data.aws_iam_policy_document.lambda_permissions.json
}

resource "aws_iam_role_policy_attachment" "lambda_permissions" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_permissions.arn
}
```

---

### `security_group.tf`
```hcl
# Security group for Lambda ENIs.
# No inbound rules needed (Lambda ENIs are not addressable targets for inbound traffic).
# Egress is scoped down; adjust destination CIDRs/prefix lists to your actual
# dependencies (e.g., VPC endpoints, RDS SG) instead of 0.0.0.0/0 where possible.
resource "aws_security_group" "lambda" {
  name        = "${var.project_name}-lambda-sg"
  description = "Security group for ${var.project_name} Lambda function"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, {
    Name = "${var.project_name}-lambda-sg"
  })
}

# Example: allow HTTPS egress only (e.g., to call AWS APIs via VPC endpoints
# or external HTTPS APIs). Prefer referencing VPC endpoint / peer security
# groups instead of 0.0.0.0/0 whenever the destination is known.
resource "aws_security_group_rule" "lambda_egress_https" {
  type              = "egress"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  security_group_id = aws_security_group.lambda.id
  cidr_blocks       = ["0.0.0.0/0"] # Tighten to specific endpoint/prefix lists if possible
  description       = "Allow outbound HTTPS (AWS APIs, Secrets Manager, etc.)"
}

# No egress rule for other ports is created — deny-by-default for anything else.
```

---

### `lambda.tf`
```hcl
# Dedicated, encrypted CloudWatch Log Group — must exist before the function
# so log encryption/retention is enforced from the first invocation.
resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${var.project_name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.lambda.arn

  tags = var.tags
}

# Dead-letter queue for failed asynchronous invocations (operational resilience)
resource "aws_sqs_queue" "dlq" {
  name                              = "${var.project_name}-lambda-dlq"
  kms_master_key_id                 = aws_kms_key.lambda.id
  kms_data_key_reuse_period_seconds = 300

  tags = var.tags
}

resource "aws_lambda_function" "this" {
  function_name = var.project_name
  description   = "Securely configured Lambda function for ${var.project_name}"

  filename         = var.lambda_zip_path
  source_code_hash = filebase64sha256(var.lambda_zip_path)

  handler = var.lambda_handler
  runtime = var.lambda_runtime

  role                           = aws_iam_role.lambda_exec.arn
  memory_size                    = var.lambda_memory_size
  timeout                        = var.lambda_timeout
  reserved_concurrent_executions = var.reserved_concurrent_executions

  # Environment variables encrypted at rest with our CMK.
  # Only non-sensitive config here — secrets are fetched at runtime via
  # Secrets Manager using the IAM permission scoped above.
  kms_key_arn = aws_kms_key.lambda.arn
  environment {
    variables = merge(var.non_sensitive_env_vars, {
      SECRET_ARN = var.secrets_manager_secret_arn # reference only, not the value
    })
  }

  # Network isolation: attach to private subnets with no public IP assignment
  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [aws_security_group.lambda.id]
  }

  # Distributed tracing enabled
  tracing_config {
    mode = "Active"
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.dlq.arn
  }

  # Ensure log group and IAM permissions exist before the function is created
  depends_on = [
    aws_cloudwatch_log_group.lambda,
    aws_iam_role_policy_attachment.lambda_permissions
  ]

  tags = var.tags
}
```

---

### `outputs.tf`
```hcl
output "lambda_function_arn" {
  description = "ARN of the deployed Lambda function"
  value       = aws_lambda_function.this.arn
}

output "lambda_role_arn" {
  description = "ARN of the Lambda execution role"
  value       = aws_iam_role.lambda_exec.arn
}

output "kms_key_arn" {
  description = "ARN of the KMS key used for env var and log encryption"
  value       = aws_kms_key.lambda.arn
}

output "security_group_id" {
  description = "Security group ID attached to the Lambda ENIs"
  value       = aws_security_group.lambda.id
}

output "log_group_name" {
  description = "CloudWatch Log Group for the function"
  value       = aws_cloudwatch_log_group.lambda.name
}
```

---

## Security Design Notes

| Control | Implementation |
|---|---|
| **Least-privilege IAM** | Custom policy scoped to the specific log group, KMS key, and one named Secrets Manager ARN — no `*` resource wildcards except where AWS mandates it (ENI lifecycle actions). |
| **No hard-coded secrets** | Only the secret's **ARN** is passed as an env var; the function retrieves the actual value at runtime via `secretsmanager:GetSecretValue`, scoped to that one secret. |
| **Environment variable encryption** | A dedicated customer-managed KMS key (`kms_key_arn`) encrypts environment variables, not the AWS-default key, enabling key rotation and access auditing. |
| **VPC isolation** | Function ENIs are placed only in supplied **private subnets** (no IGW route), with a purpose-built security group instead of the VPC default SG. |
| **Network egress control** | Security group denies all inbound and restricts egress to HTTPS (443); tighten further to VPC endpoint/prefix-list CIDRs for full lockdown. |
| **X-Ray tracing** | `tracing_config { mode = "Active" }` enables distributed tracing for observability and anomaly detection. |
| **Log encryption & retention** | CloudWatch Log Group is pre-created with the same CMK and a bounded retention period, preventing indefinite unencrypted log accumulation. |
| **Blast-radius limiting** | `reserved_concurrent_executions` caps concurrency; a DLQ (also KMS-encrypted) captures failed async invocations for review instead of silent loss. |
| **Key policy hygiene** | KMS key policy explicitly grants root account control, scoped decrypt to the Lambda role, and scoped access to CloudWatch Logs via `EncryptionContext` condition. |

### Recommended follow-ups
- Add **VPC Interface Endpoints** (Secrets Manager, KMS, CloudWatch Logs, STS) so the security group egress rule can be scoped to endpoint ENIs instead of `0.0.0.0/0`.
- Enable **AWS Lambda Code Signing (CodeSign)** to ensure only trusted, signed deployment packages run.
- Store the zip artifact in a **versioned, encrypted S3 bucket** with `source_code_hash` validation instead of local `filename` for CI/CD pipelines.
- Integrate **AWS Config / Security Hub** rules to continuously verify these controls remain enforced post-deployment.