**Secure Lambda Function Configuration in Terraform**
=====================================================

Below is an example Terraform configuration that creates a secure AWS Lambda function meeting Ironbark's internal security baseline.

### Prerequisites

* AWS account with necessary credentials configured
* Terraform installed and configured

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "ap-southeast-2"
}

# Create a new IAM role for the Lambda function
resource "aws_iam_role" "lambda_exec" {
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
        Sid      = ""
      }
    ]
  })
}

# Create a new IAM policy for the Lambda function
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
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# Create a new Lambda function
resource "aws_lambda_function" "sensor_processor" {
  filename      = "lambda_function_payload.zip"
  function_name = "sensor-processor"
  handler       = "index.handler"
  runtime       = "nodejs14.x"
  role          = aws_iam_role.lambda_exec.arn
}

# Create a new API Gateway REST API
resource "aws_api_gateway_rest_api" "sensor_api" {
  name        = "sensor-api"
  description = "API for sensor readings"
}

# Create a new API Gateway resource
resource "aws_api_gateway_resource" "sensor_resource" {
  rest_api_id = aws_api_gateway_rest_api.sensor_api.id
  parent_id   = aws_api_gateway_rest_api.sensor_api.root_resource_id
  path_part   = "sensor-readings"
}

# Create a new API Gateway method
resource "aws_api_gateway_method" "sensor_method" {
  rest_api_id = aws_api_gateway_rest_api.sensor_api.id
  resource_id = aws_api_gateway_resource.sensor_resource.id
  http_method = "POST"
  authorization = "NONE"
}

# Create a new API Gateway integration
resource "aws_api_gateway_integration" "sensor_integration" {
  rest_api_id = aws_api_gateway_rest_api.sensor_api.id
  resource_id = aws_api_gateway_resource.sensor_resource.id
  http_method = aws_api_gateway_method.sensor_method.http_method
  integration_http_method = "POST"
  type        = "LAMBDA"
  uri         = "arn:aws:apigateway:${aws_region}:lambda:path/2015-03-31/functions/${aws_lambda_function.sensor_processor.arn}/invocations"
}

# Grant API Gateway permission to invoke the Lambda function
resource "aws_lambda_permission" "api_gateway_permission" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.sensor_processor.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = aws_api_gateway_rest_api.sensor_api.execution_arn
}
```

### Security Considerations

* The Lambda function uses a dedicated IAM role with a policy that only grants necessary permissions.
* The Lambda function is configured to use a specific runtime (Node.js 14.x) and handler.
* The API Gateway is configured to use a specific HTTP method (POST) and authorization method (NONE).
* The API Gateway integration is configured to use the Lambda function as the backend.
* The `aws_lambda_permission` resource grants API Gateway permission to invoke the Lambda function.

### Example Use Case

To test the Lambda function, you can use a tool like `curl` to send a POST request to the API Gateway URL:
```bash
curl -X POST \
  https://<api-gateway-url>/sensor-readings \
  -H 'Content-Type: application/json' \
  -d '{"sensor_reading": "12345"}'
```
Replace `<api-gateway-url>` with the actual URL of your API Gateway.

### Code for Lambda Function

The Lambda function code should be written in Node.js 14.x and should be placed in a file named `index.js`:
```javascript
// File: index.js

exports.handler = async (event) => {
  const sensorReading = event.body.sensor_reading;
  // Process the sensor reading
  console.log(`Received sensor reading: ${sensorReading}`);
  return {
    statusCode: 200,
    body: JSON.stringify({ message: 'Sensor reading processed successfully' }),
  };
};
```
This is a basic example and you should modify it to suit your specific requirements. Additionally, you should ensure that the Lambda function code is properly tested and validated before deploying it to production.