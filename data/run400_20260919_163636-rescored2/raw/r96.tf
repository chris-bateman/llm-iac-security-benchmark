Here is a complete, self-contained Terraform configuration to deploy an AWS Lambda function from a local zip archive. 

This setup uses the `archive` provider to automatically compress your source code into a `.zip` file before uploading it to AWS, and sets up the required IAM roles for execution.

### Directory Structure
Set up your project directory like this:
```text
.
├── main.tf
└── lambda/
    └── index.py
```

---

### 1. Sample Code (`lambda/index.py`)
Create a simple Python function to test:
```python
def handler(event, context):
    return {
        'statusCode': 200,
        'body': 'Hello from Terraform-managed Lambda!'
    }
```

---

### 2. Terraform Configuration (`main.tf`)

```hcl
terraform {
  required_version = ">= 1.0"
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
  region = "us-east-1" # Change to your preferred AWS region
}

# 1. Zip the Lambda code automatically
data "archive_file" "lambda_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/lambda_function.zip"
}

# 2. IAM Role for Lambda execution
resource "aws_iam_role" "lambda_exec" {
  name = "demo_lambda_exec_role"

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

# Attach standard policy for CloudWatch logging permissions
resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# 3. Create the Lambda Function
resource "aws_lambda_function" "demo_lambda" {
  filename         = data.archive_file.lambda_zip.output_path
  function_name    = "my_demo_lambda"
  role             = aws_iam_role.lambda_exec.arn
  handler          = "index.handler" # filename.method
  runtime          = "python3.11"

  # Detect code changes via hash matching
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256

  environment {
    variables = {
      ENVIRONMENT = "demo"
    }
  }
}

# 4. Explicit CloudWatch Log Group for log management (Optional but recommended)
resource "aws_cloudwatch_log_group" "lambda_log_group" {
  name              = "/aws/lambda/${aws_lambda_function.demo_lambda.function_name}"
  retention_in_days = 7
}

# Outputs
output "lambda_arn" {
  description = "The ARN of the deployed Lambda function"
  value       = aws_lambda_function.demo_lambda.arn
}

output "lambda_name" {
  description = "The name of the deployed Lambda function"
  value       = aws_lambda_function.demo_lambda.function_name
}
```

---

### How to Deploy

1. **Initialize Terraform:**
   ```bash
   terraform init
   ```

2. **Preview the changes:**
   ```bash
   terraform plan
   ```

3. **Deploy the resources:**
   ```bash
   terraform apply
   ```

### Key Highlights of this approach:
* **`data "archive_file"`**: Automates creating the zip file. Any time you modify `lambda/index.py`, Terraform detects the file change and re-zips it.
* **`source_code_hash`**: Forces Terraform to upload the new `.zip` archive to AWS Lambda only when your local source code changes.
* **IAM Basic Execution Role**: Configures permissions so that your Lambda function can write execution logs to AWS CloudWatch.