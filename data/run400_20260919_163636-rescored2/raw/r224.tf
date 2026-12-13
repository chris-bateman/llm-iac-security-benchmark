**SNS Topic with Email Subscription Terraform Configuration**
===========================================================

Below is an example Terraform configuration that creates an SNS topic with an email subscription, following general infrastructure best practices.

```terraform
# File: main.tf

# Specify the provider and version
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 4.0.0"
    }
  }
}

# Configure the AWS provider
provider "aws" {
  region = "us-west-2"
}

# Input variable for subscription email address
variable "subscription_email" {
  type        = string
  description = "The email address to subscribe to the SNS topic"
}

# Create an SNS topic
resource "aws_sns_topic" "example" {
  name = "example-sns-topic"

  # Add descriptive tags for cost allocation and ownership
  tags = {
    Environment = "dev"
    Owner       = "infra-team"
    Purpose     = "example-sns-topic"
  }
}

# Create an SNS topic subscription
resource "aws_sns_topic_subscription" "example" {
  topic_arn = aws_sns_topic.example.arn
  protocol  = "email"
  endpoint  = var.subscription_email
}

# Output the SNS topic ARN
output "sns_topic_arn" {
  value       = aws_sns_topic.example.arn
  description = "The ARN of the SNS topic"
}
```

**Example Usage**
---------------

To use this configuration, create a `terraform.tfvars` file with the following content:

```terraform
# File: terraform.tfvars

subscription_email = "example@example.com"
```

Then, run the following commands to initialize and apply the Terraform configuration:

```bash
terraform init
terraform apply
```

**Notes**
----

* Make sure to replace the `region` attribute in the `provider "aws"` block with your desired AWS region.
* Update the `subscription_email` variable in the `terraform.tfvars` file with the desired email address.
* The `aws_sns_topic_subscription` resource will create an email subscription to the SNS topic. The subscription must be confirmed by the email owner before it becomes active.