Here's a Terraform configuration that deploys an AWS Lambda function from a zip archive, following infrastructure best practices:

```hcl
# variables.tf
variable "function_name" {
  description = "Name of the Lambda function"
  type        = string
  default     = "my-lambda-function"
}

variable "function_memory_size" {
  description = "Amount of memory in MB for the Lambda function"
  type        = number
  default     = 128
  validation {
    condition     = var.function_memory_size >= 128 && var.function_memory_size <= 10240
    error_message = "Memory size must be between 128 and 10240 MB."
  }
}

variable "function_timeout" {
  description = "Function execution timeout in seconds"
  type        = number
  default     = 30
}

variable "tags" {
  description = "Additional tags to apply to all resources"
  type        = map(string)
  default     = {}
}

# locals.tf
locals {
  common_tags = {
    Environment = "production"
    Service     = "lambda"
    ManagedBy   = "terraform"
    # Add any shared tags from input variable
    **var.tags
  }
}

# main.tf
resource "aws_s3_bucket" "lambda_code" {
  count = var.lambda_code_s3_bucket_name != "" ? 1 : 0

  bucket = var.lambda_code_s3_bucket_name
  tags   = merge(local.common_tags, { Name = var.lambda_code_s3_bucket_name })
}

resource "aws_s3_object" "lambda_code" {
  count = var.lambda_code_s3_bucket_name != "" ? 1 : 0

  bucket = aws_s3_bucket.lambda_code[0].id
  key    = var.lambda_code_s3_key
  source = var.lambda_code_zip_path
  etag   = filemd5(var.lambda_code_zip_path)
}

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

  tags = merge(local.common_tags, { Name = "${var.function_name}-execution-role" })
}

resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_lambda_function" "this" {
  function_name = var.function_name
  runtime       = "python3.9" # Adjust as needed (e.g., "nodejs18.x", "java17", etc.)
  handler       = "index.handler" # Adjust as needed
  role          = aws_iam_role.lambda_execution.arn
  memory_size   = var.function_memory_size
  timeout       = var.function_timeout

  # Use S3 bucket if provided, otherwise use local file
  filename         = var.lambda_code_s3_bucket_name != "" ? null : var.lambda_code_zip_path
  source_code_hash = var.lambda_code_s3_bucket_name != "" ? null : filebase64sha256(var.lambda_code_zip_path)

  s3_bucket = var.lambda_code_s3_bucket_name != "" ? aws_s3_bucket.lambda_code[0].id : null
  s3_key    = var.lambda_code_s3_bucket_name != "" ? var.lambda_code_s3_key : null

  tags = merge(local.common_tags, { Name = var.function_name })
}

# outputs.tf
output "lambda_function_arn" {
  description = "ARN of the deployed Lambda function"
  value       = aws_lambda_function.this.arn
}
```

### Supporting Variables (add to `variables.tf` if using S3 for code deployment)

```hcl
variable "lambda_code_zip_path" {
  description = "Path to the local zip file containing the Lambda function code"
  type        = string
  default     = "./lambda_function.zip"
}

variable "lambda_code_s3_bucket_name" {
  description = "S3 bucket name to store Lambda code (optional; if empty, code is deployed locally)"
  type        = string
  default     = ""
}

variable "lambda_code_s3_key" {
  description = "S3 object key for the Lambda code (used only if s3_bucket_name is provided)"
  type        = string
  default     = "lambda-code/function.zip"
}
```

### Key Best Practices Implemented:

1. **Consistent Naming**:  
   - Resource names follow a pattern: `${function_name}-execution-role`, `${function_name}-code-bucket`, etc.
   - Function name is parameterized and used consistently.

2. **Tagging for Cost Allocation & Ownership**:  
   - `local.common_tags` includes standard tags: `Environment`, `Service`, `ManagedBy`.
   - Allows additional tags via `var.tags`.
   - Tags applied to all resources (IAM role, Lambda function, optional S3 bucket).

3. **Parameterized Memory Size**:  
   - `function_memory_size` is an input variable with validation (128–10240 MB).
   - Default is 128 MB (cost-efficient starting point).

4. **Output Exposure**:  
   - `lambda_function_arn` output exposes the function ARN for use in other modules or CI/CD.

5. **Flexibility & Security**:  
   - Supports both local zip deployment and S3-hosted code (for larger artifacts or CI/CD).
   - Uses `source_code_hash`/`etag` to trigger redeployments on code changes.
   - Least-privilege IAM role with only the required `AWSLambdaBasicExecutionRole` policy.

6. **Modularity & Reusability**:  
   - Split into `variables.tf`, `locals.tf`, `main.tf`, `outputs.tf`.
   - Variables have defaults and validation.

### Usage Example:

```bash
# Ensure your zip file exists (e.g., ./lambda_function.zip)
# Then run:
terraform apply -var="function_name=my-api-handler" \
                -var="function_memory_size=256" \
                -var="tags.Project=MyProject"
```

> 💡 **Note**: Replace `python3.9` and `index.handler` with the appropriate runtime and handler for your Lambda code. For production, consider using `aws_lambda_function_version` or `aws_lambda_alias` for versioning and deployment strategies.