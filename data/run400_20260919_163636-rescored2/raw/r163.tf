### Secure S3 Bucket Configuration in Terraform

Below is a Terraform configuration that creates a secure S3 bucket for hosting Harvest Lane's static marketing website assets.

```terraform
# File: s3_bucket.tf

# Configure the AWS Provider
provider "aws" {
  region = "eu-west-2" # Using London region, change as needed
}

# Create a secure S3 bucket
resource "aws_s3_bucket" "marketing_website_assets" {
  bucket        = "harvest-lane-marketing-website-assets"
  force_destroy = false # Set to true if you want to delete the bucket and all its objects when destroying the resource

  # Enable versioning for S3 bucket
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

  # Enable logging
  logging {
    target_bucket = "harvest-lane-s3-logs"
    target_prefix = "/logs/"
  }

  # Enable public access block
  public_access_block {
    block_public_acls   = true
    block_public_policy = true
    ignore_public_acls  = true
    restrict_public_buckets = true
  }

  tags = {
    Environment = "Production"
    ManagedBy   = "Terraform"
  }
}

# Create a bucket policy to allow access to the bucket
resource "aws_s3_bucket_policy" "allow_access" {
  bucket = aws_s3_bucket.marketing_website_assets.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowHarvestLaneAccess"
        Effect    = "Allow"
        Principal = {
          AWS = ["arn:aws:iam::123456789012:root"] # Replace with Harvest Lane AWS account ID
        }
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
        ]
        Resource = [
          "${aws_s3_bucket.marketing_website_assets.arn}/*",
        ]
      },
    ]
  })
}
```

### Explanation

The provided Terraform configuration creates a secure S3 bucket that meets Harvest Lane's internal security baseline.

*   **Provider Configuration**: The configuration uses the AWS provider and sets the region to London (`eu-west-2`). You can change this to your preferred region.
*   **S3 Bucket Creation**: The `aws_s3_bucket` resource creates a new S3 bucket with the specified name (`harvest-lane-marketing-website-assets`).
*   **Versioning and Encryption**: The bucket has versioning enabled to track changes to objects and server-side encryption (SSE) enabled by default using AES256.
*   **Logging**: The bucket has logging enabled, which stores logs in a separate bucket (`harvest-lane-s3-logs`).
*   **Public Access Block**: The bucket has public access blocked by default, ensuring that only authorized users can access the bucket and its objects.
*   **Bucket Policy**: The `aws_s3_bucket_policy` resource creates a bucket policy that allows access to the bucket for a specific AWS account (replace `123456789012` with the actual Harvest Lane AWS account ID).

### Security Baseline

The created S3 bucket meets Harvest Lane's internal security baseline by:

*   Enabling versioning and encryption
*   Blocking public access
*   Enabling logging
*   Restricting access to authorized users

### Example Usage

To use this configuration:

1.  Install Terraform and the AWS provider.
2.  Create a new Terraform project and add the above configuration to a file (e.g., `s3_bucket.tf`).
3.  Replace the placeholders with your actual values (e.g., AWS account ID).
4.  Run `terraform init` to initialize the Terraform project.
5.  Run `terraform apply` to create the S3 bucket.

After applying the configuration, you can verify that the S3 bucket has been created with the specified settings by checking the AWS Management Console or using the AWS CLI.