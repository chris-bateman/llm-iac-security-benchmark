# Terraform Lambda Function Configuration

This configuration deploys an AWS Lambda function from a zip archive, following infrastructure best practices including consistent naming, resource tagging, parameterized inputs, and useful outputs.

## File Structure

```
.
├── main.tf
├── variables.tf
├── outputs.tf
├── versions.tf
└── src/
    └── index.js  (or your handler source)
```

## `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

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

  default_tags {
    tags = local.common_tags
  }
}
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project name, used as a prefix for resource naming and tagging."
  type        = string
  default     = "my-app"
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "owner" {
  description = "Owner or team responsible for this resource, used for cost allocation and accountability."
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center code used for billing allocation."
  type        = string
  default     = "cc-0000"
}

variable "function_name" {
  description = "Base name of the Lambda function (will be prefixed with project/environment)."
  type        = string
  default     = "processor"
}

variable "lambda_source_dir" {
  description = "Path to the directory containing the Lambda function source code."
  type        = string
  default     = "./src"
}

variable "lambda_handler" {
  description = "Function entrypoint in the format file.method."
  type        = string
  default     = "index.handler"
}

variable "lambda_runtime" {
  description = "Runtime identifier for the Lambda function."
  type        = string
  default     = "nodejs20.x"
}

variable "memory_size" {
  description = "Amount of memory in MB allocated to the Lambda function. Must be between 128 and 10240 in 1MB increments."
  type        = number
  default     = 128

  validation {
    condition     = var.memory_size >= 128 && var.memory_size <= 10240
    error_message = "memory_size must be between 128 and 10240 MB."
  }
}

variable "timeout" {
  description = "Amount of time (in seconds) the Lambda function has to run before it is terminated."
  type        = number
  default     = 10
}

variable "log_retention_days" {
  description = "Number of days to retain Lambda CloudWatch logs."
  type        = number
  default     = 14
}

variable "environment_variables" {
  description = "Map of environment variables to pass to the Lambda function."
  type        = map(string)
  default     = {}
}

variable "additional_tags" {
  description = "Additional tags to merge with the common tag set."
  type        = map(string)
  default     = {}
}
```

## `main.tf`

```hcl
locals {
  # Consistent naming convention: <project>-<environment>-<resource>
  name_prefix = "${var.project}-${var.environment}"
  lambda_name = "${local.name_prefix}-${var.function_name}"

  # Centralised tag set applied everywhere, plus resource-specific overrides
  common_tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "terraform"
    },
    var.additional_tags
  )
}

# ---------------------------------------------------------------------------
# Package the Lambda source into a zip archive
# ---------------------------------------------------------------------------
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = var.lambda_source_dir
  output_path = "${path.module}/build/${local.lambda_name}.zip"
}

# ---------------------------------------------------------------------------
# IAM Role for Lambda execution
# ---------------------------------------------------------------------------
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
  name               = "${local.lambda_name}-exec-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.lambda_name}-exec-role"
  })
}

resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# ---------------------------------------------------------------------------
# CloudWatch Log Group (explicit, to control retention and tagging)
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "lambda_logs" {
  name              = "/aws/lambda/${local.lambda_name}"
  retention_in_days = var.log_retention_days

  tags = merge(local.common_tags, {
    Name = "${local.lambda_name}-logs"
  })
}

# ---------------------------------------------------------------------------
# Lambda Function
# ---------------------------------------------------------------------------
resource "aws_lambda_function" "this" {
  function_name = local.lambda_name
  description   = "Lambda function for ${var.project} (${var.environment})"

  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  handler = var.lambda_handler
  runtime = var.lambda_runtime

  role        = aws_iam_role.lambda_exec.arn
  memory_size = var.memory_size
  timeout     = var.timeout

  dynamic "environment" {
    for_each = length(var.environment_variables) > 0 ? [1] : []
    content {
      variables = var.environment_variables
    }
  }

  depends_on = [
    aws_iam_role_policy_attachment.lambda_basic_execution,
    aws_cloudwatch_log_group.lambda_logs,
  ]

  tags = merge(local.common_tags, {
    Name = local.lambda_name
  })
}
```

## `outputs.tf`

```hcl
output "lambda_function_arn" {
  description = "The ARN of the deployed Lambda function."
  value       = aws_lambda_function.this.arn
}

output "lambda_function_name" {
  description = "The name of the deployed Lambda function."
  value       = aws_lambda_function.this.function_name
}

output "lambda_function_invoke_arn" {
  description = "The invocation ARN of the Lambda function (useful for API Gateway integrations)."
  value       = aws_lambda_function.this.invoke_arn
}

output "lambda_execution_role_arn" {
  description = "The ARN of the IAM role used by the Lambda function."
  value       = aws_iam_role.lambda_exec.arn
}

output "lambda_log_group_name" {
  description = "The name of the CloudWatch Log Group for the Lambda function."
  value       = aws_cloudwatch_log_group.lambda_logs.name
}
```

## `src/index.js` (example handler)

```javascript
exports.handler = async (event) => {
  console.log("Event received:", JSON.stringify(event));
  return {
    statusCode: 200,
    body: JSON.stringify({ message: "Hello from Lambda!" }),
  };
};
```

## Example `terraform.tfvars`

```hcl
aws_region    = "eu-west-1"
project       = "orders-service"
environment   = "prod"
owner         = "backend-team"
cost_center   = "cc-1234"
function_name = "order-processor"
memory_size   = 256
timeout       = 15

environment_variables = {
  LOG_LEVEL = "info"
}

additional_tags = {
  Compliance = "pci-dss"
}
```

## Key best practices applied

| Practice | Implementation |
|---|---|
| **Consistent naming** | `local.name_prefix` and `local.lambda_name` combine `project-environment-resource`, applied to the function, role, and log group. |
| **Cost allocation & ownership tags** | `local.common_tags` centralises `Project`, `Environment`, `Owner`, `CostCenter`, `ManagedBy`, applied via `default_tags` on the provider and merged per-resource. |
| **Parameterised memory** | `memory_size` variable with validation (128–10240 MB range). |
| **ARN output** | `lambda_function_arn` output, plus supporting outputs (`invoke_arn`, role ARN, log group) for downstream integration. |
| **Least privilege IAM** | Dedicated execution role scoped with only the basic execution policy — extend with additional policies as needed. |
| **Deterministic packaging** | `archive_file` data source with `source_code_hash` ensures redeploys only on source changes. |
| **Explicit log management** | Dedicated `aws_cloudwatch_log_group` with configurable retention avoids unmanaged, indefinite log storage. |
| **Input validation** | `validation` blocks on `environment` and `memory_size` catch misconfiguration early. |

You can extend this further with VPC config, dead-letter queues, provisioned concurrency, or a `for_each`-based multi-function pattern as your needs grow.