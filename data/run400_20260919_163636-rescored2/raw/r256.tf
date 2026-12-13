Sure — here’s a minimal Terraform configuration to deploy an AWS Lambda function from a ZIP file.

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
  region = "us-east-1"
}

# IAM role for Lambda
resource "aws_iam_role" "lambda_exec_role" {
  name = "lambda_exec_role_tf"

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

# Attach basic execution policy (CloudWatch Logs)
resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_exec_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Lambda function from local ZIP archive
resource "aws_lambda_function" "my_lambda" {
  function_name = "my-zip-lambda"
  role          = aws_iam_role.lambda_exec_role.arn
  runtime       = "python3.12"
  handler       = "lambda_function.lambda_handler"

  # Path to your ZIP file
  filename = "${path.module}/lambda.zip"

  # Ensures Terraform updates function code when ZIP changes
  source_code_hash = filebase64sha256("${path.module}/lambda.zip")

  timeout = 10
  memory_size = 128

  depends_on = [aws_iam_role_policy_attachment.lambda_basic_execution]
}

output "lambda_name" {
  value = aws_lambda_function.my_lambda.function_name
}
```

### Notes
- Put your deployment package at `./lambda.zip` (same folder as this Terraform file).
- For Python, ensure ZIP contains `lambda_function.py` with:
  ```python
  def lambda_handler(event, context):
      return {"statusCode": 200, "body": "Hello from Lambda"}
  ```

If you want, I can also provide a version that **builds the ZIP automatically** using Terraform’s `archive_file` data source.