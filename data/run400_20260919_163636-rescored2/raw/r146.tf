Here is a production-ready Terraform configuration that deploys an AWS Lambda function from a ZIP package using standard best practices.

### Project Structure

You can put this configuration into a single file (`main.tf`) or split it into standard Terraform files (`variables.tf`, `main.tf`, `outputs.tf`).

```hcl
# ==============================================================================
# Terraform & Provider Configuration
# ==============================================================================

terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ==============================================================================
# Input Variables
# ==============================================================================

variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region where resources will be deployed."
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Deployment environment (e.g., dev, staging, prod)."
}

variable "project_name" {
  type        = string
  default     = "my-app"
  description = "Project name used to build consistent resource naming prefixes."
}

variable "lambda_memory_size" {
  type        = number
  default     = 128
  description = "Amount of memory in MB allocated to the Lambda Function (128 to 10240)."

  validation {
    condition     = var.lambda_memory_size >= 128 && var.lambda_memory_size <= 10240
    error_message = "Memory size must be between 128 MB and 10,240 MB."
  }
}

variable "tags" {
  type        = map(string)
  description = "Resource tags used for cost allocation, ownership, and governance."
  default = {
    Project     = "my-app"
    Environment = "dev"
    Owner       = "DevOps"
    ManagedBy   = "Terraform"
  }
}

# ==============================================================================
# Local Values (Consistent Naming Convention)
# ==============================================================================

locals {
  name_prefix = "${var.project_name}-${var.environment}"
}

# ==============================================================================
# Archive Source Code
# Generates a zip package dynamically (or reference an existing zip file)
# ==============================================================================

data "archive_file" "lambda_source" {
  type        = "zip"
  output_path = "${path.module}/dist/lambda_function.zip"

  source {
    content  = <<EOF
exports.handler = async (event) => {
    console.log("Event received:", JSON.stringify(event, null, 2));
    return {
        statusCode: 200,
        body: JSON.stringify({ message: "Hello from Terraform Lambda!" }),
    };
};
EOF
    filename = "index.js"
  }
}

# ==============================================================================
# IAM Role & Execution Policy
# ==============================================================================

resource "aws_iam_role" "lambda_exec" {
  name = "${local.name_prefix}-lambda-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action    = "sts:AssumeRole"
        Effect    = "Allow"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
      }
    ]
  })

  tags = merge(
    var.tags,
    {
      Name = "${local.name_prefix}-lambda-exec-role"
    }
  )
}

# Attach AWS managed basic execution policy for CloudWatch logs write access
resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# ==============================================================================
# Lambda Function Resource
# ==============================================================================

resource "aws_lambda_function" "this" {
  filename         = data.archive_file.lambda_source.output_path
  function_name    = "${local.name_prefix}-processor"
  role             = aws_iam_role.lambda_exec.arn
  handler          = "index.handler"
  runtime          = "nodejs18.x"
  memory_size      = var.lambda_memory_size
  timeout          = 15

  # Triggers automatic redeployment when source code zip contents change
  source_code_hash = data.archive_file.lambda_source.output_base64sha256

  tags = merge(
    var.tags,
    {
      Name = "${local.name_prefix}-processor"
    }
  )

  # Explicit dependency to avoid race condition during IAM creation
  depends_on = [
    aws_iam_role_policy_attachment.lambda_basic_execution
  ]
}

# ==============================================================================
# Outputs
# ==============================================================================

output "lambda_function_arn" {
  description = "The Amazon Resource Name (ARN) identifying the Lambda Function."
  value       = aws_lambda_function.this.arn
}

output "lambda_function_name" {
  description = "The name of the deployed Lambda Function."
  value       = aws_lambda_function.this.function_name
}
```

---

### Key Best Practices Applied:

1. **Consistent Resource Naming:** Uses local variables (`local.name_prefix`) combined with environment and project names (`my-app-dev-processor`).
2. **Tagging Standard:** All taggable resources ingest `var.tags` augmented with dynamic `Name` tags for clear identification, ownership, and cost tracking.
3. **Parameterization:** Memory size is exposed via `var.lambda_memory_size` along with validation rules checking standard Lambda memory limits.
4. **Automatic Deployment Triggering:** `source_code_hash` uses `output_base64sha256` from `data.archive_file` to ensure code changes trigger automatic Lambda updates upon running `terraform apply`.
5. **IAM Dependencies:** Uses `depends_on` on the IAM policy attachment to prevent initial deployment failures when permissions haven't finished propagating.