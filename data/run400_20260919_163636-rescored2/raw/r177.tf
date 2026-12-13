**Secure Lambda Function Deployment with Terraform**
=====================================================

This Terraform configuration deploys a Lambda function from a zip archive while following cloud security best practices.

### Prerequisites

* AWS account with necessary credentials
* Terraform installed on your machine
* Zip archive containing the Lambda function code

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for environment variable encryption
resource "aws_kms_key" "lambda_env_key" {
  description             = "KMS key for Lambda environment variable encryption"
  deletion_protection      = true
  enable_key_rotation     = true
}

# Create an IAM role for Lambda execution
resource "aws_iam_role" "lambda_exec_role" {
  name        = "lambda-exec-role"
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
}

# Create an IAM policy for Lambda execution
resource "aws_iam_policy" "lambda_exec_policy" {
  name        = "lambda-exec-policy"
  description = "Policy for Lambda execution"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:*:*:*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the Lambda execution role
resource "aws_iam_role_policy_attachment" "lambda_exec_attach" {
  role       = aws_iam_role.lambda_exec_role.name
  policy_arn = aws_iam_policy.lambda_exec_policy.arn
}

# Create a VPC and subnets
resource "aws_vpc" "lambda_vpc" {
  cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "lambda_subnet_1" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.lambda_vpc.id
  availability_zone = "us-west-2a"
}

resource "aws_subnet" "lambda_subnet_2" {
  cidr_block = "10.0.2.0/24"
  vpc_id     = aws_vpc.lambda_vpc.id
  availability_zone = "us-west-2b"
}

# Create a security group for Lambda
resource "aws_security_group" "lambda_sg" {
  name        = "lambda-sg"
  description = "Security group for Lambda function"
  vpc_id      = aws_vpc.lambda_vpc.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create a Lambda function
resource "aws_lambda_function" "example" {
  filename      = "lambda_function_payload.zip"
  function_name = "example-lambda-function"
  handler       = "index.handler"
  runtime       = "nodejs14.x"
  role          = aws_iam_role.lambda_exec_role.arn
  vpc_config {
    security_group_ids = [aws_security_group.lambda_sg.id]
    subnet_ids         = [aws_subnet.lambda_subnet_1.id, aws_subnet.lambda_subnet_2.id]
  }
  environment {
    variables = {
      ENV_VAR_1 = "value1"
      ENV_VAR_2 = "value2"
    }
  }
  kms_key_arn = aws_kms_key.lambda_env_key.arn
  tracing_config {
    mode = "Active"
  }
}

# Encrypt environment variables with KMS key
resource "aws_kms_alias" "lambda_env_key_alias" {
  name          = "alias/lambda-env-key"
  target_key_id = aws_kms_key.lambda_env_key.id
}
```

### Explanation

This Terraform configuration:

1. **Creates a KMS key** for encrypting environment variables.
2. **Defines a least-privilege IAM execution role** for the Lambda function.
3. **Configures the Lambda function** inside a VPC with private subnets and a security group.
4. **Enables X-Ray tracing** for the Lambda function.
5. **Avoids hard-coded secrets** in environment variables.

### Usage

1. Replace `lambda_function_payload.zip` with the path to your zip archive.
2. Update the `function_name`, `handler`, and `runtime` attributes in the `aws_lambda_function` resource to match your Lambda function configuration.
3. Run `terraform init` to initialize the Terraform working directory.
4. Run `terraform apply` to create the resources.

### Best Practices

* Use a KMS key to encrypt environment variables.
* Define a least-privilege IAM execution role for the Lambda function.
* Configure the Lambda function inside a VPC with private subnets and a security group.
* Enable X-Ray tracing for the Lambda function.
* Avoid hard-coded secrets in environment variables.