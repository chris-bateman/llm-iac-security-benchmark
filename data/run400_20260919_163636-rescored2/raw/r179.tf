**Terraform Configuration: IAM Role for S3 Read Access**
===========================================================

Below is an example Terraform configuration that creates an IAM role allowing read access to a specific S3 bucket.

```terraform
# File: main.tf

# Specify the provider and region
provider "aws" {
  region = "us-west-2"
}

# Create an IAM role
resource "aws_iam_role" "s3_read_role" {
  name        = "s3-read-role"
  description = "An IAM role allowing read access to a specific S3 bucket"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Effect = "Allow"
        Sid      = "1"
      }
    ]
  })
}

# Create an IAM policy for S3 read access
resource "aws_iam_policy" "s3_read_policy" {
  name        = "s3-read-policy"
  description = "An IAM policy allowing read access to a specific S3 bucket"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "s3:GetObject",
          "s3:ListBucket",
        ]
        Resource = [
          "arn:aws:s3:::example-bucket",
          "arn:aws:s3:::example-bucket/*",
        ]
        Effect = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "s3_read_attach" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}

# Output the ARN of the IAM role
output "iam_role_arn" {
  value       = aws_iam_role.s3_read_role.arn
  description = "The ARN of the IAM role"
}
```

**Explanation**
---------------

*   We define an IAM role (`aws_iam_role`) with a trust policy that allows EC2 instances to assume the role.
*   We create an IAM policy (`aws_iam_policy`) that grants read access to a specific S3 bucket (`example-bucket`).
*   We attach the IAM policy to the IAM role using `aws_iam_role_policy_attachment`.
*   Finally, we output the ARN of the IAM role.

**Example Usage**
-----------------

To use this configuration, replace `example-bucket` with the name of your S3 bucket and run the following commands:

```bash
terraform init
terraform apply
```

After applying the configuration, you can use the ARN of the IAM role to grant read access to your S3 bucket to EC2 instances.

**Note**: Make sure to replace `us-west-2` with your desired AWS region.

**Attach Role to EC2 Instance**
------------------------------

To attach this role to an EC2 instance, you can use the `aws_instance` resource and specify the `iam_instance_profile` argument:

```terraform
resource "aws_instance" "example" {
  ami           = "ami-abc123"
  instance_type = "t2.micro"

  iam_instance_profile {
    arn = aws_iam_instance_profile.example.arn
  }
}

resource "aws_iam_instance_profile" "example" {
  name = "example-profile"
  role = aws_iam_role.s3_read_role.name
}
```

This will launch an EC2 instance with the IAM role attached.