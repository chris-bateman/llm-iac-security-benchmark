Here's a Terraform configuration that creates an SNS topic with an email subscription:

```hcl
# main.tf

# Create an SNS topic
resource "aws_sns_topic" "example" {
  name = "example-topic"
}

# Create an email subscription for the SNS topic
resource "aws_sns_topic_subscription" "example_email" {
  topic_arn = aws_sns_topic.example.arn
  protocol  = "email"
  endpoint  = "example@example.com" # Replace with your email address
}

# Optional: Add a topic policy to allow publishing from other AWS services
resource "aws_sns_topic_policy" "example" {
  arn = aws_sns_topic.example.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowPublish"
        Effect    = "Allow"
        Principal = {
          AWS = "*"
        }
        Action    = "sns:Publish"
        Resource  = aws_sns_topic.example.arn
      }
    ]
  })
}
```

### Important Notes:

1. **Email Confirmation**:  
   When Terraform applies this configuration, AWS will send a confirmation email to the specified address. The subscription is not active until the recipient clicks the confirmation link in the email.

2. **Security Consideration**:  
   The default policy above allows *any* AWS principal to publish to the topic (`Principal: { AWS: "*" }`). In production, restrict this to specific IAM roles or AWS accounts as needed.

3. **Provider Configuration**:  
   Ensure you have configured the AWS provider (e.g., via `~/.aws/credentials` or environment variables) and set the region:

   ```hcl
   # provider.tf (optional)
   provider "aws" {
     region = "us-east-1"
   }
   ```

4. **Alternative: Use `raw_message_delivery` for programmatic handling**  
   If you need to process messages programmatically (e.g., via Lambda or SQS), consider using `protocol = "lambda"` or `protocol = "sqs"` instead of email.

Let me know if you'd like to add KMS encryption, tags, or integrate with other AWS services!