Here's a Terraform configuration that deploys an AWS Lambda function from a local zip archive.

### Prerequisites
1. A zip file containing your Lambda code (e.g., `lambda_function.zip`)
2. AWS provider configured with credentials
3. Terraform installed locally

### Terraform Configuration (`main.tf`)

```hcl
# 1. Configure the AWS Provider
provider "aws" {
  region = "us-east-1" # Change to your desired region
}

# 2. Create an IAM Role for the Lambda function
resource "aws_iam_role" "lambda_role" {
  name = "lambda_execution_role"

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

# Attach the AWS managed Lambda basic execution policy
resource "aws_iam_role_policy_attachment" "lambda_basic" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

# Optionally, attach other policies (e.g., for S3, DynamoDB, etc.)
# resource "aws_iam_role_policy_attachment" "lambda_extra" {
#   role       = aws_iam_role.lambda_role.name
#   policy_arn = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
# }

# 3. Create the Lambda function from a zip file
resource "aws_lambda_function" "example" {
  function_name = "my-lambda-function"
  handler       = "index.handler" # Entry point in your code (e.g., index.js:handler)
  runtime       = "nodejs18.x"    # Change to match your runtime (e.g., python3.9, java17)
  role          = aws_iam_role.lambda_role.arn
  filename      = "lambda_function.zip" # Path to your local zip file
  # source_code_hash = filebase64sha256("lambda_function.zip") # Optional: ensures update on change
  # timeout       = 30
  # memory_size   = 128
}

# 4. (Optional) Output the Lambda ARN
output "lambda_arn" {
  value = aws_lambda_function.example.arn
}
```

### Key Notes:
- **`filename`**: Must be a path to a local zip file (relative or absolute).
- **`source_code_hash`**: Recommended to trigger redeployment when the zip changes. Use `filebase64sha256()` (or `filemd5()` for older Terraform versions).
- **Handler**: Format is `<filename>.<function_name>` (e.g., `app.main` for Python, `index.handler` for Node.js).
- **Runtime**: Must match your code language (e.g., `python3.11`, `nodejs20.x`, `java21`, `dotnet8`).
- **Permissions**: Ensure your IAM role includes necessary permissions beyond basic execution (e.g., for S3, SQS, etc.).

### To Deploy:
1. Save the code as `main.tf`.
2. Place your zip file (`lambda_function.zip`) in the same directory.
3. Run:
   ```bash
   terraform init
   terraform apply
   ```

Let me know if you need support for environment variables, VPC configuration, or event sources (e.g., API Gateway, S3).