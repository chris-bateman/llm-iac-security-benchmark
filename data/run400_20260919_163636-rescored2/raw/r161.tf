**Terraform Configuration for S3 Bucket**
=====================================

Below is an example Terraform configuration that provisions an S3 bucket for hosting static assets.

```terraform
# File: main.tf

# Specify the provider and version
provider "aws" {
  region = "us-west-2"
}

# Create an S3 bucket
resource "aws_s3_bucket" "static_assets_bucket" {
  bucket        = "my-static-assets-bucket"
  force_destroy = true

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
}

# Create an S3 bucket policy for public read access
resource "aws_s3_bucket_policy" "public_read_policy" {
  bucket = aws_s3_bucket.static_assets_bucket.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "PublicReadGetObject"
        Effect    = "Allow"
        Principal = "*"
        Action    = "s3:GetObject"
        Resource = [
          "${aws_s3_bucket.static_assets_bucket.arn}/*",
        ]
      },
    ]
  })
}

# Enable public access for the bucket
resource "aws_s3_bucket_public_access_block" "public_access" {
  bucket = aws_s3_bucket.static_assets_bucket.id

  block_public_acls   = false
  block_public_policy = false
  ignore_public_acls  = false
}
```

**Explanation**
---------------

*   We specify the AWS provider and region in the `provider` block.
*   We create an S3 bucket with versioning and server-side encryption enabled.
*   We create an S3 bucket policy that allows public read access to objects in the bucket.
*   We enable public access for the bucket by setting `block_public_acls`, `block_public_policy`, and `ignore_public_acls` to `false`.

**Example Usage**
-----------------

To use this configuration:

1.  Install Terraform if you haven't already.
2.  Create a new directory for your Terraform project and navigate to it in your terminal/command prompt.
3.  Create a file named `main.tf` and paste the above configuration into it.
4.  Replace the `bucket` name with a unique name of your choice.
5.  Run `terraform init` to initialize the Terraform working directory.
6.  Run `terraform apply` to apply the configuration and create the S3 bucket.

**Note**: Make sure you have the necessary AWS credentials configured on your machine to use this configuration. You can do this by creating a file at `~/.aws/credentials` with your AWS access key and secret key. Alternatively, you can set the `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` environment variables.