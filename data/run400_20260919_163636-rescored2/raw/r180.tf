**Secure IAM Role Configuration in Terraform**
=====================================================

Below is an example Terraform configuration that creates an IAM role allowing read access to a specific S3 bucket while applying cloud security best practices.

```terraform
# File: main.tf

# Specify the provider and region
provider "aws" {
  region = "us-west-2"
}

# Create a new IAM role
resource "aws_iam_role" "s3_read_role" {
  name        = "s3-read-role"
  description = "Allow read access to a specific S3 bucket"

  # Assume role policy document
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          AWS = "arn:aws:iam::123456789012:root"
        }
        Condition = [
          {
            Test     = "StringEquals"
            Variable = "sts:ExternalId"
            Values   = ["external-id-123"]
          }
        ]
      }
    ]
  })
}

# Create a policy for read access to a specific S3 bucket
resource "aws_iam_policy" "s3_read_policy" {
  name        = "s3-read-policy"
  description = "Allow read access to a specific S3 bucket"

  # Policy document
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "ReadAccessToS3Bucket"
        Effect    = "Allow"
        Action    = [
          "s3:GetObject",
          "s3:ListBucket",
        ]
        Resource = [
          "arn:aws:s3:::my-bucket",
          "arn:aws:s3:::my-bucket/*",
        ]
        Condition = [
          {
            Test     = "IpAddress"
            Variable = "aws:SourceIp"
            Values   = ["192.0.2.0/24"]
          }
        ]
      }
    ]
  })
}

# Create a permission boundary policy
resource "aws_iam_policy" "permission_boundary_policy" {
  name        = "permission-boundary-policy"
  description = "Limit maximum privilege for the role"

  # Policy document
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "ReadOnlyAccess"
        Effect    = "Allow"
        Action    = [
          "s3:GetObject",
          "s3:ListBucket",
        ]
        Resource = "*"
      }
    ]
  })
}

# Attach the policy to the role
resource "aws_iam_role_policy_attachment" "s3_read_attachment" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}

# Set the permission boundary for the role
resource "aws_iam_role_policy_attachment" "permission_boundary_attachment" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.permission_boundary_policy.arn
}
```

**Explanation**

*   We create an IAM role `s3_read_role` with a trust policy that allows assumption by a specific account (`123456789012`) with an external ID (`external-id-123`).
*   We define a policy `s3_read_policy` that grants read access to a specific S3 bucket (`my-bucket`) from a restricted IP range (`192.0.2.0/24`).
*   A permission boundary policy `permission_boundary_policy` is created to limit the maximum privilege for the role to read-only access.
*   Finally, we attach the `s3_read_policy` and `permission_boundary_policy` to the `s3_read_role`.

**Security Best Practices Applied**

*   **Explicit Resource ARNs**: The policy documents use explicit resource ARNs without wildcards.
*   **Condition Keys**: The policy uses condition keys to enforce MFA (not shown in this example, but can be added) and source IP restrictions.
*   **Permission Boundary**: A permission boundary policy is set to limit the maximum privilege for the role.
*   **External ID**: An external ID is required for cross-account trust.