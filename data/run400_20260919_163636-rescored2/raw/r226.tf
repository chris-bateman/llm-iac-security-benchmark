**Lambda Function Deployment Configuration**
=============================================

Below is an example Terraform configuration that deploys a Lambda function from a zip archive, following general infrastructure best practices.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Input variable for Lambda function memory size
variable "lambda_memory_size" {
  type        = number
  description = "The memory size of the Lambda function in MB"
  default     = 128
}

# Create a zip archive for the Lambda function
data "archive_file" "lambda_archive" {
  type        = "zip"
  source_dir = "${path.module}/lambda_function_code"
  output_path = "${path.module}/lambda_function_archive.zip"
}

# Create an IAM role for the Lambda function
resource "aws_iam_role" "lambda_role" {
  name        = "lambda-execution-role"
  description = "Execution role for Lambda function"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "lambda.amazonaws.com"
        }
        Effect = "Allow"
      }
    ]
  })

  tags = {
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Create an IAM policy for the Lambda function
resource "aws_iam_policy" "lambda_policy" {
  name        = "lambda-execution-policy"
  description = "Execution policy for Lambda function"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
        ]
        Resource = "arn:aws:logs:*:*:*"
        Effect    = "Allow"
      }
    ]
  })

  tags = {
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# Create the Lambda function
resource "aws_lambda_function" "example" {
  filename      = data.archive_file.lambda_archive.output_path
  function_name = "example-lambda-function"
  handler       = "index.handler"
  runtime       = "nodejs14.x"
  role          = aws_iam_role.lambda_role.arn
  memory_size   = var.lambda_memory_size

  tags = {
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Output the Lambda function ARN
output "lambda_function_arn" {
  value       = aws_lambda_function.example.arn
  description = "The ARN of the Lambda function"
}
```

**Explanation**

*   This configuration uses the AWS provider and assumes you have the necessary credentials configured.
*   The `lambda_memory_size` input variable allows you to parameterize the memory size of the Lambda function.
*   The `data.archive_file` resource creates a zip archive of the Lambda function code.
*   The `aws_iam_role` and `aws_iam_policy` resources create an IAM role and policy for the Lambda function, respectively.
*   The `aws_lambda_function` resource creates the Lambda function using the zip archive and IAM role.
*   The `output` block exposes the Lambda function ARN as an output.

**Example Usage**

To use this configuration, create a new directory for your Terraform project and add the above code to a file named `main.tf`. Create a new directory named `lambda_function_code` in the same directory, and add your Lambda function code to it (e.g., `index.js`).

```javascript
// File: lambda_function_code/index.js
exports.handler = async (event) => {
  console.log('Lambda function executed');
  return {
    statusCode: 200,
    body: JSON.stringify('Hello from Lambda!'),
  };
};
```

Run `terraform init` to initialize the Terraform working directory, then run `terraform apply` to deploy the Lambda function. You can customize the `lambda_memory_size` variable by running `terraform apply -var lambda_memory_size=256`, for example.

After deployment, you can access the Lambda function ARN by running `terraform output lambda_function_arn`.