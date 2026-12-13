**Terraform Configuration: SNS Topic with Email Subscription**
===========================================================

Below is an example Terraform configuration that creates an Amazon Simple Notification Service (SNS) topic and an email subscription.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create an SNS topic
resource "aws_sns_topic" "example_topic" {
  name = "example-sns-topic"
}

# Create an email subscription
resource "aws_sns_topic_subscription" "example_subscription" {
  topic_arn = aws_sns_topic.example_topic.arn
  protocol  = "email"
  endpoint  = "recipient@example.com"
}

# Output the ARN of the SNS topic
output "sns_topic_arn" {
  value       = aws_sns_topic.example_topic.arn
  description = "The ARN of the SNS topic"
}
```

**Explanation:**

*   We configure the AWS provider with the desired region.
*   We create an SNS topic with a unique name using the `aws_sns_topic` resource.
*   We create an email subscription for the SNS topic using the `aws_sns_topic_subscription` resource, specifying the topic ARN, protocol (`email`), and endpoint (recipient's email address).
*   Finally, we output the ARN of the SNS topic.

**Note:** 

*   Make sure to replace `"us-west-2"` with your desired AWS region.
*   Replace `"recipient@example.com"` with the desired recipient's email address.
*   This configuration assumes that you have already set up your AWS credentials.

**Verification:**

To verify that the email subscription is working, you can publish a message to the SNS topic using the AWS Management Console or AWS CLI. The recipient should receive an email with a confirmation link. After confirming the subscription, the recipient will receive emails for any messages published to the SNS topic.

**Example Usage:**

1.  Initialize Terraform: `terraform init`
2.  Apply the configuration: `terraform apply`
3.  Verify the SNS topic and subscription in the AWS Management Console.

**Additional Steps for Email Subscription:**

*   After creating the subscription, AWS will send a confirmation email to the recipient.
*   The recipient must confirm the subscription by clicking on the confirmation link in the email.

**Tips and Variations:**

*   You can modify the `protocol` attribute in the `aws_sns_topic_subscription` resource to use other subscription protocols, such as `sms`, `http`, or `https`.
*   You can also use Terraform variables to make the configuration more flexible and reusable. For example, you can define variables for the topic name, email endpoint, and AWS region.