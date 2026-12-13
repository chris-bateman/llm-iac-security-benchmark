**Terraform Configuration: SQS Queue with Dead-Letter Queue**
===========================================================

Below is an example Terraform configuration that provisions an SQS queue with a dead-letter queue.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a dead-letter queue
resource "aws_sqs_queue" "dead_letter_queue" {
  name = "dead-letter-queue"
}

# Create a standard SQS queue
resource "aws_sqs_queue" "main_queue" {
  name = "main-queue"

  # Redrive policy to send messages to dead-letter queue after 1 minute
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dead_letter_queue.arn
    maxReceiveCount     = 5
  })
}

# Output the ARN of the main queue and dead-letter queue
output "main_queue_arn" {
  value = aws_sqs_queue.main_queue.arn
}

output "dead_letter_queue_arn" {
  value = aws_sqs_queue.dead_letter_queue.arn
}
```

**Explanation**
---------------

*   We first configure the AWS provider with the desired region.
*   We create a dead-letter queue using the `aws_sqs_queue` resource.
*   We create a standard SQS queue and configure its `redrive_policy` to send messages to the dead-letter queue after a specified number of receives (in this case, 5).
*   Finally, we output the ARNs of the main queue and dead-letter queue.

**Example Usage**
-----------------

To use this configuration, save it to a file named `main.tf`, then run the following commands:

```bash
terraform init
terraform apply
```

This will provision the SQS queue with a dead-letter queue in your AWS account.

**Note**: Make sure to replace the `region` variable with your desired AWS region.

**Destroy Resources**
--------------------

To delete the resources created by this configuration, run:

```bash
terraform destroy
```