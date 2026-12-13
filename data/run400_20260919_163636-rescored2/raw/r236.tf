**CloudFront Distribution with S3 Origin and Origin Access Identity**
====================================================================

Below is an example Terraform configuration that creates an S3 bucket, an origin access identity, and a CloudFront distribution.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create an S3 bucket
resource "aws_s3_bucket" "example_bucket" {
  bucket        = "example-bucket-terraform"
  force_destroy = true

  tags = {
    Environment = "dev"
    Terraform    = "true"
  }
}

# Create an S3 bucket policy
resource "aws_s3_bucket_policy" "example_bucket_policy" {
  bucket = aws_s3_bucket.example_bucket.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowCloudFrontAccess"
        Effect    = "Allow"
        Principal = {
          CanonicalUser = aws_cloudfront_origin_access_identity.example_oai.id
        }
        Action    = "s3:GetObject"
        Resource = "${aws_s3_bucket.example_bucket.arn}/*"
      }
    ]
  })
}

# Create an origin access identity
resource "aws_cloudfront_origin_access_identity" "example_oai" {
  comment = "example-origin-access-identity"
}

# Input variable for default root object
variable "default_root_object" {
  type        = string
  default     = "index.html"
  description = "The default root object to serve from the S3 bucket"
}

# Create a CloudFront distribution
resource "aws_cloudfront_distribution" "example_distribution" {
  aliases = []

  origins {
    domain_name              = aws_s3_bucket.example_bucket.bucket_regional_domain_name
    origin_id                = "s3-origin"
    s3_origin_config {
      origin_access_identity = aws_cloudfront_origin_access_identity.example_oai.cloudfront_access_identity_path
    }
  }

  enabled             = true
  default_root_object = var.default_root_object

  default_cache_behavior {
    allowed_methods  = ["GET", "HEAD"]
    cached_methods   = ["GET", "HEAD"]
    default_ttl     = 0
    min_ttl         = 0
    max_ttl         = 0
    forwarder_query_string = false
    target_origin_id = "s3-origin"
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }

  tags = {
    Environment = "dev"
    Terraform    = "true"
  }
}

# Output the distribution domain name
output "distribution_domain_name" {
  value       = aws_cloudfront_distribution.example_distribution.domain_name
  description = "The domain name of the CloudFront distribution"
}
```

**Explanation**
---------------

*   The Terraform configuration creates an S3 bucket, an S3 bucket policy, an origin access identity, and a CloudFront distribution.
*   The S3 bucket policy grants access to the origin access identity.
*   The origin access identity is used to restrict access to the S3 bucket, allowing only CloudFront to access the bucket's objects.
*   The `default_root_object` variable is used to parameterize the default root object to serve from the S3 bucket.
*   The distribution's domain name is exposed as an output.

**Example Usage**
-----------------

To use this configuration, save it to a file named `main.tf`, then run the following commands:

```bash
terraform init
terraform apply
```

After applying the configuration, you can access the distribution's domain name using the following command:

```bash
terraform output distribution_domain_name
```

This will output the domain name of the CloudFront distribution. You can use this domain name to access your S3 bucket's content via CloudFront.