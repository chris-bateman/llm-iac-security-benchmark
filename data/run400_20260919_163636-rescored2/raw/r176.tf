**Deploying a Lambda Function from a Zip Archive with Terraform**
====================================================================

This Terraform configuration deploys a Lambda function from a zip archive.

### Prerequisites

*   AWS account with necessary credentials configured
*   Terraform installed on your machine
*   Zip archive containing your Lambda function code

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a zip archive data source
data "archive_file" "lambda_archive" {
  type        = "zip"
  source_file = "lambda_function.py"
  output_path = "lambda_function.zip"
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
}

# Create an IAM policy for the Lambda function
resource "aws_iam_policy" "lambda_policy" {
  name        = "lambda-execution-policy"
  description = "Policy for Lambda function execution"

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

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_role.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# Create a Lambda function
resource "aws_lambda_function" "example" {
  filename      = data.archive_file.lambda_archive.output_path
  function_name = "example-lambda-function"
  handler       = "lambda_function.lambda_handler"
  runtime       = "python3.9"
  role          = aws_iam_role.lambda_role.arn
}
```

### Explanation

*   The configuration starts by specifying the AWS provider and region.
*   It then creates a zip archive data source using the `archive_file` data source, which packages the `lambda_function.py` file into a zip archive named `lambda_function.zip`.
*   An IAM role and policy are created for the Lambda function, allowing it to execute and write logs to CloudWatch.
*   The IAM policy is attached to the IAM role using the `aws_iam_role_policy_attachment` resource.
*   Finally, the `aws_lambda_function` resource is used to create a Lambda function from the zip archive.

### Example Use Case

Suppose you have a Python Lambda function in a file named `lambda_function.py`:

```python
# File: lambda_function.py

def lambda_handler(event, context):
    return {
        'statusCode': 200,
        'body': 'Hello, World!'
    }
```

To deploy this Lambda function using Terraform:

1.  Create a new directory for your Terraform project and navigate into it.
2.  Create a file named `main.tf` and paste the provided Terraform configuration into it.
3.  Replace `lambda_function.py` with the path to your actual Lambda function code.
4.  Run `terraform init` to initialize the Terraform working directory.
5.  Run `terraform apply` to create the Lambda function and its dependencies.

After the deployment is complete, you can test your Lambda function by invoking it using the AWS CLI or the AWS Management Console.