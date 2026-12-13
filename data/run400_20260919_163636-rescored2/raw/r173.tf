**CloudWatch Log Group Terraform Configuration**
=====================================================

Below is an example Terraform configuration that creates a CloudWatch log group for an application.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a CloudWatch log group
resource "aws_cloudwatch_log_group" "app_log_group" {
  name              = "/application/logs"
  retention_in_days = 30
  tags = {
    Environment = "dev"
    Application = "my-app"
  }
}
```

### Explanation

*   We start by specifying the AWS provider and the region where our resources will be created.
*   We then define a `aws_cloudwatch_log_group` resource, which represents a CloudWatch log group.
*   The `name` attribute specifies the name of the log group. In this case, we're using a prefix `/application/logs` to organize our logs.
*   The `retention_in_days` attribute specifies the number of days to retain the logs in the log group. You can adjust this based on your log retention requirements.
*   Finally, we add some tags to the log group to categorize it by environment and application.

### Example Usage

To use this configuration, save it to a file named `main.tf`, then run the following commands:

```bash
terraform init
terraform apply
```

This will create the CloudWatch log group in your AWS account.

### Tips and Variations

*   You can customize the log group name and retention period to suit your needs.
*   You can add more tags to the log group to categorize it further.
*   If you want to create a log group with a specific KMS key, you can specify the `kms_key_arn` attribute.

```terraform
resource "aws_cloudwatch_log_group" "app_log_group" {
  name              = "/application/logs"
  retention_in_days = 30
  kms_key_arn       = aws_kms_key.log_key.arn
  tags = {
    Environment = "dev"
    Application = "my-app"
  }
}
```