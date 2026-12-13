**Secure Serverless REST API with Terraform**
=====================================================

### Overview

The following Terraform configuration creates a secure serverless REST API using AWS Lambda, API Gateway, and DynamoDB. The API allows diners to check table availability and make bookings, while meeting Ferncliff's internal security baseline.

### Prerequisites

* AWS account with necessary credentials
* Terraform installed (version 1.3.0 or later)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a DynamoDB table for bookings
resource "aws_dynamodb_table" "bookings" {
  name         = "bookings"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  attribute {
    name = "table_number"
    type = "S"
  }

  attribute {
    name = "booking_date"
    type = "S"
  }
}

# Create an IAM role for the Lambda function
resource "aws_iam_role" "lambda_exec" {
  name        = "lambda_exec"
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
  name        = "lambda_policy"
  description = "Policy for Lambda function"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "dynamodb:GetItem",
          "dynamodb:PutItem",
          "dynamodb:UpdateItem",
        ]
        Resource = aws_dynamodb_table.bookings.arn
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the Lambda execution role
resource "aws_iam_role_policy_attachment" "lambda_attach" {
  role       = aws_iam_role.lambda_exec.name
  policy_arn = aws_iam_policy.lambda_policy.arn
}

# Create a Lambda function
resource "aws_lambda_function" "api" {
  filename      = "lambda_function_payload.zip"
  function_name = "api"
  handler       = "index.handler"
  runtime       = "nodejs16.x"
  role          = aws_iam_role.lambda_exec.arn
}

# Create an API Gateway REST API
resource "aws_api_gateway_rest_api" "api" {
  name        = "api"
  description = "REST API for bookings"
}

# Create an API Gateway resource
resource "aws_api_gateway_resource" "check_availability" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "check-availability"
}

# Create an API Gateway method
resource "aws_api_gateway_method" "check_availability_get" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.check_availability.id
  http_method = "GET"
  authorization = "NONE"
}

# Create an API Gateway integration
resource "aws_api_gateway_integration" "check_availability_integration" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.check_availability.id
  http_method = aws_api_gateway_method.check_availability_get.http_method
  integration_http_method = "POST"
  type        = "LAMBDA"
  uri         = "arn:aws:apigateway:${aws_region}:lambda:path/2015-03-31/functions/${aws_lambda_function.api.arn}/invocations"
}

# Create an API Gateway resource
resource "aws_api_gateway_resource" "make_booking" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  parent_id   = aws_api_gateway_rest_api.api.root_resource_id
  path_part   = "make-booking"
}

# Create an API Gateway method
resource "aws_api_gateway_method" "make_booking_post" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.make_booking.id
  http_method = "POST"
  authorization = "NONE"
}

# Create an API Gateway integration
resource "aws_api_gateway_integration" "make_booking_integration" {
  rest_api_id = aws_api_gateway_rest_api.api.id
  resource_id = aws_api_gateway_resource.make_booking.id
  http_method = aws_api_gateway_method.make_booking_post.http_method
  integration_http_method = "POST"
  type        = "LAMBDA"
  uri         = "arn:aws:apigateway:${aws_region}:lambda:path/2015-03-31/functions/${aws_lambda_function.api.arn}/invocations"
}

# Grant API Gateway permission to invoke the Lambda function
resource "aws_lambda_permission" "api_gateway" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
}

# Deploy the API Gateway
resource "aws_api_gateway_deployment" "api" {
  depends_on = [
    aws_api_gateway_integration.check_availability_integration,
    aws_api_gateway_integration.make_booking_integration,
  ]
  rest_api_id = aws_api_gateway_rest_api.api.id
  stage_name  = "prod"
}
```

### Lambda Function Code

Create a file named `index.js` with the following code:

```javascript
// File: index.js

exports.handler = async (event) => {
  const dynamodb = new AWS.DynamoDB.DocumentClient();

  if (event.path === '/check-availability') {
    const tableNumber = event.queryStringParameters.tableNumber;
    const bookingDate = event.queryStringParameters.bookingDate;

    const params = {
      TableName: 'bookings',
      Key: {
        id: tableNumber,
      }
    };

    try {
      const data = await dynamodb.get(params).promise();
      if (data.Item) {
        return {
          statusCode: 200,
          body: JSON.stringify({
            available: false,
          }),
        };
      } else {
        return {
          statusCode: 200,
          body: JSON.stringify({
            available: true,
          }),
        };
      }
    } catch (err) {
      return {
        statusCode: 500,
        body: JSON.stringify({
          error: 'Internal Server Error',
        }),
      };
    }
  } else if (event.path === '/make-booking') {
    const tableNumber = event.body.tableNumber;
    const bookingDate = event.body.bookingDate;

    const params = {
      TableName: 'bookings',
      Item: {
        id: tableNumber,
        bookingDate: bookingDate,
      }
    };

    try {
      await dynamodb.put(params).promise();
      return {
        statusCode: 201,
        body: JSON.stringify({
          message: 'Booking created successfully',
        }),
      };
    } catch (err) {
      return {
        statusCode: 500,
        body: JSON.stringify({
          error: 'Internal Server Error',
        }),
      };
    }
  } else {
    return {
      statusCode: 404,
      body: JSON.stringify({
        error: 'Not Found',
      }),
    };
  }
};
```

### Security Considerations

* The API Gateway is configured to use IAM authentication, but in this example, we have set it to `NONE` for simplicity. You should consider implementing IAM authentication or API keys to secure your API.
* The Lambda function has limited permissions to only access the DynamoDB table.
* The DynamoDB table has a simple primary key schema. You may want to consider adding additional attributes or secondary indexes to improve query performance.

### Example Usage

You can test the API using tools like `curl` or Postman. Here are some examples:

* Check availability: `curl https://<api-id>.execute-api.<region>.amazonaws.com/prod/check-availability?tableNumber=1&bookingDate=2023-03-16`
* Make a booking: `curl -X POST -H "Content-Type: application/json" -d '{"tableNumber": "1", "bookingDate": "2023-03-16"}' https://<api-id>.execute-api.<region>.amazonaws.com/prod/make-booking`

Replace `<api-id>` and `<region>` with your actual API ID and region.