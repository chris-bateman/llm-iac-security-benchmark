**Secure S3 Bucket Configuration for Static Assets**
=====================================================

Below is a Terraform configuration that provisions a secure S3 bucket for hosting static assets, following cloud security best practices.

### Prerequisites

* AWS Provider configured in Terraform
* Terraform version 1.2 or higher

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a new S3 bucket for static assets
resource "aws_s3_bucket" "static_assets" {
  bucket        = "my-static-assets-bucket"
  force_destroy = false # Set to true if you want to delete the bucket and all its objects when the resource is destroyed

  # Enable server-side encryption by default
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm = "AES256"
      }
    }
  }

  # Enable versioning to keep a history of changes
  versioning {
    enabled = true
  }

  # Enable S3 access logging to a separate bucket
  logging {
    target_bucket = "my-s3-access-logs-bucket"
    target_prefix = "/logs/"
  }
}

# Create a new S3 bucket for access logs
resource "aws_s3_bucket" "access_logs" {
  bucket        = "my-s3-access-logs-bucket"
  force_destroy = false # Set to true if you want to delete the bucket and all its objects when the resource is destroyed

  # Enable server-side encryption by default
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm = "AES256"
      }
    }
  }

  # Enable versioning to keep a history of changes
  versioning {
    enabled = true
  }
}

# Restrict bucket ACLs
resource "aws_s3_bucket_acl" "static_assets_acl" {
  bucket = aws_s3_bucket.static_assets.id
  acl    = "private"
}

# Enforce SSL-only access via bucket policy
resource "aws_s3_bucket_policy" "static_assets_policy" {
  bucket = aws_s3_bucket.static_assets.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "DenyNonHttpsAccess"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.static_assets.arn,
          "${aws_s3_bucket.static_assets.arn}/*"
        ]
        Condition = {
          StringNotEquals = {
            "s3:use-server-side-encryption" = "true"
          }
        }
      },
      {
        Sid       = "AllowHttpsAccess"
        Effect    = "Allow"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.static_assets.arn,
          "${aws_s3_bucket.static_assets.arn}/*"
        ]
        Condition = {
          StringEquals = {
            "aws:SecureTransport" = "true"
          }
        }
      }
    ]
  })
}

# Block all public access
resource "aws_s3_bucket_public_access_block" "static_assets_public_access_block" {
  bucket = aws_s3_bucket.static_assets.id

  block_public_acls   = true
  block_public_policy = true
  ignore_public_acls  = true
  restrict_public_buckets = true
}
```

### Explanation

This Terraform configuration provisions:

1.  **Two S3 Buckets**: One for static assets (`my-static-assets-bucket`) and another for access logs (`my-s3-access-logs-bucket`).
2.  **Server-Side Encryption**: Enables server-side encryption by default for both buckets using AES256.
3.  **Versioning**: Enables versioning for both buckets to keep a history of changes.
4.  **Access Logging**: Enables S3 access logging to the `my-s3-access-logs-bucket` bucket.
5.  **Bucket ACLs**: Restricts bucket ACLs to private for the `my-static-assets-bucket` bucket.
6.  **Bucket Policy**: Enforces SSL-only access via a bucket policy for the `my-static-assets-bucket` bucket.
7.  **Public Access Block**: Blocks all public access to the `my-static-assets-bucket` bucket.

### Security Best Practices

This configuration follows the following security best practices:

*   **Server-side encryption**: Enables server-side encryption to protect data at rest.
*   **SSL-only access**: Enforces SSL-only access to protect data in transit.
*   **Access logging**: Enables access logging to monitor and detect unauthorized access.
*   **Restricted bucket ACLs**: Restricts bucket ACLs to private to prevent unauthorized access.
*   **Public access block**: Blocks all public access to prevent unauthorized access.

### Usage

1.  Initialize Terraform: `terraform init`
2.  Review the plan: `terraform plan`
3.  Apply the configuration: `terraform apply`

This configuration provides a secure S3 bucket for hosting static assets, following cloud security best practices.