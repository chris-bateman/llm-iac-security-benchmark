# Terraform Configuration: Lambda Function from ZIP Archive

This configuration deploys an AWS Lambda function, including the IAM role, policy, and the ZIP archive packaging.

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
└── src/
    └── index.js  (or your function code)
```

## `main.tf`

```hcl
terraform {
  required_version = ">= 1.0"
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

# --------------------------------------------------
# Package source code into a ZIP archive
# --------------------------------------------------
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/src"
  output_path = "${path.module}/build/lambda_function.zip"
}

# --------------------------------------------------
# IAM Role for Lambda Execution
# --------------------------------------------------
resource "aws_iam_role" "lambda_exec_role" {
  name = "${var.function_name}-exec-role"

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

  tags = var.tags
}

# --------------------------------------------------
# Attach basic execution policy (CloudWatch Logs)
# --------------------------------------------------
resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_exec_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# --------------------------------------------------
# CloudWatch Log Group (optional, for retention control)
# --------------------------------------------------
resource "aws_cloudwatch_log_group" "lambda_log_group" {
  name              = "/aws/lambda/${var.function_name}"
  retention_in_days = var.log_retention_days

  tags = var.tags
}

# --------------------------------------------------
# Lambda Function
# --------------------------------------------------
resource "aws_lambda_function" "this" {
  function_name = var.function_name
  role          = aws_iam_role.lambda_exec_role.arn
  handler       = var.handler
  runtime       = var.runtime

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  memory_size = var.memory_size
  timeout     = var.timeout

  environment {
    variables = var.environment_variables
  }

  depends_on = [
    aws_iam_role_policy_attachment.lambda_basic_execution,
    aws_cloudwatch_log_group.lambda_log_group,
  ]

  tags = var.tags
}
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources in"
  type        = string
  default     = "us-east-1"
}

variable "function_name" {
  description = "Name of the Lambda function"
  type        = string
  default     = "my-lambda-function"
}

variable "handler" {
  description = "Lambda function handler (e.g., index.handler)"
  type        = string
  default     = "index.handler"
}

variable "runtime" {
  description = "Lambda runtime environment"
  type        = string
  default     = "nodejs18.x"
}

variable "memory_size" {
  description = "Amount of memory in MB for the Lambda function"
  type        = number
  default     = 128
}

variable "timeout" {
  description = "Timeout in seconds for the Lambda function"
  type        = number
  default     = 10
}

variable "log_retention_days" {
  description = "CloudWatch log retention in days"
  type        = number
  default     = 14
}

variable "environment_variables" {
  description = "Environment variables for the Lambda function"
  type        = map(string)
  default     = {}
}

variable "tags" {
  description = "Tags to apply to resources"
  type        = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
  }
}
```

## `outputs.tf`

```hcl
output "lambda_function_name" {
  description = "Name of the deployed Lambda function"
  value       = aws_lambda_function.this.function_name
}

output "lambda_function_arn" {
  description = "ARN of the deployed Lambda function"
  value       = aws_lambda_function.this.arn
}

output "lambda_invoke_arn" {
  description = "Invoke ARN of the Lambda function (useful for API Gateway)"
  value       = aws_lambda_function.this.invoke_arn
}

output "lambda_role_arn" {
  description = "ARN of the IAM role used by the Lambda function"
  value       = aws_iam_role.lambda_exec_role.arn
}
```

## `src/index.js` (Sample Function Code)

```javascript
exports.handler = async (event) => {
  console.log("Event received:", JSON.stringify(event, null, 2));

  return {
    statusCode: 200,
    body: JSON.stringify({
      message: "Hello from Lambda!",
      input: event,
    }),
  };
};
```

## Usage

1. **Add your Lambda code** to the `src/` directory.
2. **Initialize Terraform:**
   ```bash
   terraform init
   ```
3. **Review the plan:**
   ```bash
   terraform plan
   ```
4. **Apply the configuration:**
   ```bash
   terraform apply
   ```

## Notes

- **`archive_file` data source**: Requires the `hashicorp/archive` provider (auto-installed since `hashicorp/aws` uses it implicitly if declared, but you can add it explicitly):
  ```hcl
  required_providers {
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }
  ```
- **`source_code_hash`**: Ensures Terraform redeploys the function only when the ZIP content changes.
- **Runtime/Handler**: Adjust `runtime` and `handler` variables to match your language (e.g., `python3.12` with `index.lambda_handler` for Python).
- For **existing pre-built ZIPs** (not generated by Terraform), simply replace the `archive_file` data source with a direct reference:
  ```hcl
  filename         = "path/to/existing.zip"
  source_code_hash = filebase64sha256("path/to/existing.zip")
  ```

Would you like me to extend this with **API Gateway integration**, **VPC configuration**, or **multiple environment support (dev/staging/prod)**?