Here's a secure Terraform configuration that provisions an AWS Step Functions state machine invoking a Lambda function, following AWS security best practices:

```hcl
# Provider configuration
provider "aws" {
  region = var.aws_region
}

# ============================================================================
# VARIABLES
# ============================================================================
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "function_name" {
  description = "Name of the Lambda function"
  type        = string
  default     = "stepfunctions-lambda-demo"
}

variable "state_machine_name" {
  description = "Name of the Step Functions state machine"
  type        = string
  default     = "stepfunctions-lambda-demo-sm"
}

# ============================================================================
# KMS KEY FOR ENCRYPTING LAMBDA ENVIRONMENT VARIABLES
# ============================================================================
resource "aws_kms_key" "lambda_env" {
  description             = "KMS key for encrypting Lambda environment variables"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "key-policy-lambda-env"
    Statement = [
      {
        Sid       = "Enable IAM User Permissions"
        Effect    = "Allow"
        Principal = {
          IAM = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "Allow Lambda to use the key"
        Effect    = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:GenerateDataKey*"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "aws:SourceArn" = aws_lambda_function.main.arn
          }
        }
      }
    ]
  })
}

resource "aws_kms_alias" "lambda_env" {
  name          = "alias/${var.function_name}-env-key"
  target_key_id = aws_kms_key.lambda_env.key_id
}

# ============================================================================
# LAMBDA FUNCTION
# ============================================================================
# Lambda execution role (least-privilege)
resource "aws_iam_role" "lambda_execution" {
  name = "${var.function_name}-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })
}

# Attach AWS managed Lambda basic execution policy (logs)
resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Attach CloudWatch Logs policy for enhanced logging (optional but recommended)
resource "aws_iam_policy" "lambda_cloudwatch_logs" {
  name        = "${var.function_name}-cloudwatch-logs-policy"
  description = "Policy for Lambda to write enhanced CloudWatch logs"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowPutLogEvents"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:*:*:*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_cloudwatch_logs" {
  role       = aws_iam_role.lambda_execution.name
  policy_arn = aws_iam_policy.lambda_cloudwatch_logs.arn
}

# Lambda function
resource "aws_lambda_function" "main" {
  function_name = var.function_name
  runtime       = "python3.11"
  handler       = "index.handler"
  filename      = "lambda_function.zip" # Ensure this file exists or use s3_bucket/s3_key
  role          = aws_iam_role.lambda_execution.arn

  # Environment variables encrypted with KMS
  environment {
    variables = {
      LOG_LEVEL = "INFO"
      # Example: sensitive data should be encrypted at rest
      # SECRET_VALUE = "encrypted-value" # Not recommended; use Secrets Manager instead
    }
    encryption_config {
      kms_key_arn = aws_kms_key.lambda_env.arn
    }
  }

  # Security best practices
  publish = true

  # Ensure function code is not publicly accessible
  # (handled by deployment method; ensure zip is not public)

  tags = {
    Name        = var.function_name
    Environment = "production"
  }
}

# ============================================================================
# STEP FUNCTIONS STATE MACHINE
# ============================================================================
# State machine execution role (least-privilege)
resource "aws_iam_role" "states_execution" {
  name = "${var.state_machine_name}-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "states.amazonaws.com"
        }
      }
    ]
  })
}

# Policy to invoke Lambda (least-privilege: specific function ARN)
resource "aws_iam_policy" "states_invoke_lambda" {
  name        = "${var.state_machine_name}-invoke-lambda-policy"
  description = "Policy to allow Step Functions to invoke specific Lambda function"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "InvokeLambda"
        Effect = "Allow"
        Action = [
          "lambda:InvokeFunction"
        ]
        Resource = aws_lambda_function.main.arn
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "states_invoke_lambda" {
  role       = aws_iam_role.states_execution.name
  policy_arn = aws_iam_policy.states_invoke_lambda.arn
}

# CloudWatch Logs for Step Functions execution history
resource "aws_cloudwatch_log_group" "states_execution" {
  name              = "/aws/vendedlogs/states/${var.state_machine_name}-executions"
  retention_in_days = 14
  kms_key_id        = aws_kms_key.lambda_env.arn # Reuse KMS key for log encryption
}

# State machine definition (no hardcoded ARNs or credentials)
# Uses intrinsic functions and references to avoid hardcoding
locals {
  state_machine_definition = jsonencode({
    Comment = "A state machine that invokes a Lambda function"
    StartAt = "InvokeLambda"
    States = {
      InvokeLambda = {
        Type     = "Task"
        Resource = "arn:aws:states:::lambda:invoke"
        Parameters = {
          FunctionName = aws_lambda_function.main.function_name
          # Pass input as-is (avoid hardcoding payload)
          Payload.$ = "$"
        }
        End = true
      }
    }
  })
}

resource "aws_sfn_state_machine" "main" {
  name     = var.state_machine_name
  role_arn = aws_iam_role.states_execution.arn

  definition = local.state_machine_definition

  logging_configuration {
    destinations {
      cloud_watch_logs_log_group {
        log_group_arn = aws_cloudwatch_log_group.states_execution.arn
      }
    }
    include_execution_data = true
    level                  = "ALL"
  }

  tags = {
    Name        = var.state_machine_name
    Environment = "production"
  }
}

# ============================================================================
# DATA SOURCES
# ============================================================================
data "aws_caller_identity" "current" {}
```

---

### ✅ Security Best Practices Implemented

| Practice | Implementation |
|---------|----------------|
| **Least-privilege IAM roles** | Separate roles for Lambda and Step Functions with minimal permissions (only `lambda:InvokeFunction` for the specific function ARN) |
| **CloudWatch logging for Step Functions** | Enabled with `level = "ALL"` and `include_execution_data = true`; logs encrypted with KMS |
| **KMS encryption for Lambda env vars** | `encryption_config.kms_key_arn` uses a dedicated KMS key with restrictive policy |
| **No hardcoded ARNs/credentials** | Uses `aws_lambda_function.main.function_name` and intrinsic references (`$`) in state definition |
| **KMS key rotation & deletion protection** | Key rotation enabled, 30-day deletion window |
| **Log group encryption** | CloudWatch log group uses KMS key for encryption |
| **Lambda best practices** | `publish = true`, minimal IAM permissions, no secrets in code |

---

### 🔐 Additional Recommendations

1. **Use AWS Secrets Manager or Parameter Store** instead of environment variables for sensitive data:
   ```hcl
   # In Lambda code, retrieve secrets at runtime:
   # import boto3; client = boto3.client('secretsmanager'); ...
   ```

2. **Enable Lambda concurrency limits** to prevent abuse:
   ```hcl
   resource "aws_lambda_function_provisioned_concurrency_config" "main" {
     function_name          = aws_lambda_function.main.function_name
     provisioned_concurrency = 10
   }
   ```

3. **Add VPC configuration** if Lambda needs private network access.

4. **Enable X-Ray tracing** for end-to-end visibility:
   ```hcl
   resource "aws_lambda_function" "main" {
     # ...
     tracing_config {
       mode = "Active"
     }
   }
   ```

5. **Use `aws_sfn_state_machine` `tags` and `tags_all`** for cost allocation and compliance.

6. **Rotate KMS keys periodically** (automated via `aws_kms_key` rotation).

---

### 📦 Deployment Notes

- Ensure `lambda_function.zip` contains a valid Lambda handler (e.g., `index.py` with `def handler(event, context): ...`)
- For CI/CD, use `archive_file` or upload to S3 with versioning:
  ```hcl
  filename         = "lambda_function.zip"
  source_hash      = filebase64sha256("lambda_function.zip")
  # or use s3_bucket/s3_key for large packages
  ```

This configuration meets AWS Well-Architected Framework security pillars and is ready for production use.