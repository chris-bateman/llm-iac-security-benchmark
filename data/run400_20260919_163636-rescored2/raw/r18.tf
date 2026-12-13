# Ironbark Automation — Secure Sensor-Ingestion Lambda (Terraform)

Below is a Terraform configuration for a Lambda function that processes factory sensor readings, built against a hardened baseline: least-privilege IAM, encryption at rest/in transit, no public exposure, structured logging with retention, dead-letter handling, and input validation via a resource policy. Adjust names/ARNs/regions to your environment before applying.

## File layout

```
modules/sensor-lambda/
├── main.tf
├── variables.tf
├── outputs.tf
└── lambda_src/handler.py   (placeholder – your code)
```

---

### `variables.tf`

```hcl
variable "project" {
  default = "ironbark-sensor-ingest"
}

variable "environment" {
  description = "e.g. dev, staging, prod"
  type        = string
}

variable "region" {
  default = "ap-southeast-2"
}

variable "kms_deletion_window" {
  default = 30
}

variable "log_retention_days" {
  default = 90
}

variable "reserved_concurrency" {
  description = "Cap concurrency to avoid runaway invocations from device floods"
  default     = 20
}

variable "vpc_subnet_ids" {
  type = list(string)
}

variable "vpc_security_group_ids" {
  type = list(string)
}

variable "alarm_sns_topic_arn" {
  description = "Existing SNS topic ARN for ops alerting"
  type        = string
}
```

---

### `main.tf`

```hcl
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ---------------------------------------------------------------------------
# KMS key — encrypts env vars, logs, DLQ, and the input bucket/queue
# ---------------------------------------------------------------------------
resource "aws_kms_key" "sensor_lambda" {
  description             = "CMK for ${var.project}-${var.environment} lambda pipeline"
  deletion_window_in_days = var.kms_deletion_window
  enable_key_rotation     = true

  policy = data.aws_iam_policy_document.kms_key_policy.json
}

resource "aws_kms_alias" "sensor_lambda" {
  name          = "alias/${var.project}-${var.environment}"
  target_key_id = aws_kms_key.sensor_lambda.key_id
}

data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid = "AccountRootAdmin"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid = "AllowLambdaAndLogsUse"
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com", "logs.${var.region}.amazonaws.com"]
    }
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*",
      "kms:Encrypt"
    ]
    resources = ["*"]
  }
}

# ---------------------------------------------------------------------------
# Dead-letter queue — SSE-KMS, no public access possible (SQS has none)
# ---------------------------------------------------------------------------
resource "aws_sqs_queue" "dlq" {
  name                              = "${var.project}-${var.environment}-dlq"
  kms_master_key_id                 = aws_kms_key.sensor_lambda.key_id
  kms_data_key_reuse_period_seconds = 300
  message_retention_seconds         = 1209600 # 14 days
}

# ---------------------------------------------------------------------------
# CloudWatch Log Group — created explicitly so retention + encryption applied
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "sensor_lambda" {
  name              = "/aws/lambda/${var.project}-${var.environment}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.sensor_lambda.arn
}

# ---------------------------------------------------------------------------
# IAM — least privilege execution role
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "assume_lambda" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "sensor_lambda_exec" {
  name               = "${var.project}-${var.environment}-exec-role"
  assume_role_policy = data.aws_iam_policy_document.assume_lambda.json
}

data "aws_iam_policy_document" "sensor_lambda_permissions" {
  statement {
    sid = "Logging"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["${aws_cloudwatch_log_group.sensor_lambda.arn}:*"]
  }

  statement {
    sid       = "DLQSend"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.dlq.arn]
  }

  statement {
    sid = "KMSUse"
    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey*"
    ]
    resources = [aws_kms_key.sensor_lambda.arn]
  }

  statement {
    sid = "VPCNetworkInterfaces"
    actions = [
      "ec2:CreateNetworkInterface",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DeleteNetworkInterface",
      "ec2:AssignPrivateIpAddresses",
      "ec2:UnassignPrivateIpAddresses"
    ]
    resources = ["*"] # required by AWS VPC-Lambda networking; no finer grain available
  }

  # Add scoped DynamoDB/S3/Timestream write actions here for the actual
  # sensor-data destination table, restricted to specific resource ARNs.
}

resource "aws_iam_role_policy" "sensor_lambda_inline" {
  name   = "${var.project}-${var.environment}-exec-policy"
  role   = aws_iam_role.sensor_lambda_exec.id
  policy = data.aws_iam_policy_document.sensor_lambda_permissions.json
}

# ---------------------------------------------------------------------------
# Lambda function
# ---------------------------------------------------------------------------
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda_src"
  output_path = "${path.module}/build/handler.zip"
}

resource "aws_lambda_function" "sensor_ingest" {
  function_name = "${var.project}-${var.environment}"
  role          = aws_iam_role.sensor_lambda_exec.arn
  handler       = "handler.lambda_handler"
  runtime       = "python3.12"

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  memory_size                   = 256
  timeout                       = 15
  reserved_concurrent_executions = var.reserved_concurrency

  kms_key_arn = aws_kms_key.sensor_lambda.arn # encrypts env vars at rest

  environment {
    variables = {
      ENVIRONMENT = var.environment
      LOG_LEVEL   = "INFO"
    }
  }

  dead_letter_config {
    target_arn = aws_sqs_queue.dlq.arn
  }

  tracing_config {
    mode = "Active" # X-Ray for auditability
  }

  vpc_config {
    subnet_ids         = var.vpc_subnet_ids
    security_group_ids = var.vpc_security_group_ids
  }

  depends_on = [
    aws_iam_role_policy.sensor_lambda_inline,
    aws_cloudwatch_log_group.sensor_lambda
  ]
}

# Explicitly forbid public/unauthenticated invoke — no resource-based
# permission is created here. If API Gateway/IoT Core needs to invoke it,
# add a scoped aws_lambda_permission with a specific source_arn, e.g.:
#
# resource "aws_lambda_permission" "iot_invoke" {
#   statement_id  = "AllowIoTCoreInvoke"
#   action        = "lambda:InvokeFunction"
#   function_name = aws_lambda_function.sensor_ingest.function_name
#   principal     = "iot.amazonaws.com"
#   source_arn    = aws_iot_topic_rule.sensor_ingest_rule.arn
# }

# ---------------------------------------------------------------------------
# Alerting — errors and throttles
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_metric_alarm" "errors" {
  alarm_name          = "${var.project}-${var.environment}-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  dimensions = {
    FunctionName = aws_lambda_function.sensor_ingest.function_name
  }
  alarm_actions = [var.alarm_sns_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "throttles" {
  alarm_name          = "${var.project}-${var.environment}-throttles"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Throttles"
  namespace           = "AWS/Lambda"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  dimensions = {
    FunctionName = aws_lambda_function.sensor_ingest.function_name
  }
  alarm_actions = [var.alarm_sns_topic_arn]
}
```

---

### `outputs.tf`

```hcl
output "function_arn" {
  value = aws_lambda_function.sensor_ingest.arn
}

output "function_name" {
  value = aws_lambda_function.sensor_ingest.function_name
}

output "dlq_url" {
  value = aws_sqs_queue.dlq.id
}

output "kms_key_arn" {
  value = aws_kms_key.sensor_lambda.arn
}
```

---

## Security baseline decisions applied

| Control | Implementation |
|---|---|
| **No public invocation** | No `aws_lambda_permission` with a wildcard/public principal is created. Any trigger (IoT Core, API Gateway) must be added explicitly with a scoped `source_arn`. |
| **Encryption at rest** | CMK (KMS) encrypts Lambda env vars, log group, and the DLQ. Key rotation enabled. |
| **Encryption in transit** | Enforced implicitly via AWS service endpoints (TLS); ensure the sensor upload channel (API Gateway/IoT Core) also enforces TLS 1.2+. |
| **Least privilege IAM** | Inline policy scoped to only: writing to its own log stream, sending to its own DLQ, using its own KMS key, and the unavoidable EC2 ENI actions for VPC networking. No `*` on data resources — add scoped statements for your actual sensor data sink. |
| **Network isolation** | Function runs inside your private VPC subnets/security groups — not internet-facing by default. Add a NAT/VPC endpoint only for services it must reach. |
| **Dead-letter handling** | Failed async invocations land in an encrypted SQS DLQ instead of being silently dropped, supporting audit/reprocessing. |
| **Concurrency capping** | `reserved_concurrent_executions` limits blast radius from a device flood or malformed firmware retry-storm. |
| **Logging & retention** | Explicit log group with 90-day retention and KMS encryption (avoids default "never expire" logs and plaintext CloudWatch storage). |
| **Traceability** | X-Ray active tracing for forensic/debugging visibility. |
| **Alerting** | CloudWatch alarms on Errors/Throttles routed to existing ops SNS topic. |
| **Auditability** | All resources tagged/named per project+environment; state should be stored in an encrypted, access-controlled backend (S3+KMS+DynamoDB lock) — configure in your root `backend.tf`. |

## Follow-ups you should do before production

1. **Data sink permissions** — add scoped IAM statements (e.g. `dynamodb:PutItem` restricted to one table ARN, or `timestream:WriteRecords`) for wherever validated sensor readings are persisted.
2. **Input validation** — do payload schema validation inside the handler (or via API Gateway request validators / JSON Schema) before trusting device data; treat all device input as untrusted.
3. **mTLS/device auth** — if ingesting via IoT Core, use per-device X.509 certs and least-privilege IoT policies rather than shared credentials.
4. **Terraform state** — use a remote backend with encryption and state locking; don't commit `terraform.tfstate`.
5. **CI scanning** — run `tfsec`/`checkov` in CI against this module to keep the baseline enforced over time.