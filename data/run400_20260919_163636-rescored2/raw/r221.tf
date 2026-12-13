**Static S3 Bucket Configuration in Terraform**
=====================================================

Below is an example Terraform configuration that provisions an S3 bucket for hosting static assets, following general infrastructure best practices.

### Prerequisites

* Terraform installed on your machine
* AWS credentials configured

### Configuration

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

# Define a variable for the bucket name
variable "bucket_name" {
  type        = string
  description = "The name of the S3 bucket"
}

# Create an S3 bucket
resource "aws_s3_bucket" "static_assets" {
  bucket = var.bucket_name

  # Enable versioning for the bucket
  versioning {
    enabled = true
  }

  # Enable server-side encryption by default
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm = "AES256"
      }
    }
  }

  # Add tags for cost allocation and ownership
  tags = {
    Environment = "production"
    Project     = "static-website"
    Team        = "infrastructure"
    Owner       = "DevOps"
  }
}

# Expose the bucket ARN as an output
output "bucket_arn" {
  value       = aws_s3_bucket.static_assets.arn
  description = "The ARN of the S3 bucket"
}
```

### Example Usage

To use this configuration, create a `terraform.tfvars` file with the following content:

```terraform
# File: terraform.tfvars

bucket_name = "my-static-assets-bucket"
```

Then, run the following commands:

```bash
terraform init
terraform apply
```

This will create an S3 bucket with the specified name, enable versioning and server-side encryption, and add tags for cost allocation and ownership. The bucket ARN will be outputted after the creation.

### Notes

* Make sure to replace the `region` in the `provider "aws"` block with your desired AWS region.
* You can modify the `bucket_name` variable in the `terraform.tfvars` file to use a different name for your S3 bucket.
* This configuration assumes that you have the necessary permissions to create an S3 bucket in your AWS account.