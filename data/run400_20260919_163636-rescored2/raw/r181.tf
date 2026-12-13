Below is an example Terraform configuration that creates a secure IAM role for the video transcoding service to read raw footage uploads from an S3 bucket, complying with a presumed security baseline. This example assumes you're using AWS as your cloud provider, given the mention of S3.

Please note, the exact requirements of Silvergate's internal security baseline might vary, so you should adjust this configuration accordingly.

```hcl
# File: main.tf

provider "aws" {
  region = "your-region"
}

# Create a new IAM role for the video transcoding service
resource "aws_iam_role" "transcoding_service_role" {
  name        = "VideoTranscodingServiceRole"
  description = "Role for video transcoding service to read from S3"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Effect = "Allow"
      },
    ]
  })
}

# Create a policy for the transcoding service
resource "aws_iam_policy" "transcoding_service_policy" {
  name        = "VideoTranscodingServicePolicy"
  description = "Policy for video transcoding service"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "s3:GetObject",
          "s3:ListBucket",
        ]
        Resource = [
          "arn:aws:s3:::your-bucket-name",
          "arn:aws:s3:::your-bucket-name/*",
        ]
        Effect = "Allow"
      },
    ]
  })
}

# Attach the policy to the role
resource "aws_iam_role_policy_attachment" "transcoding_service_attach" {
  role       = aws_iam_role.transcoding_service_role.name
  policy_arn = aws_iam_policy.transcoding_service_policy.arn
}

# Create an IAM instance profile for EC2 instances
resource "aws_iam_instance_profile" "transcoding_service_profile" {
  name = "VideoTranscodingServiceProfile"
  role = aws_iam_role.transcoding_service_role.name
}

# Output the ARN of the role and instance profile
output "transcoding_service_role_arn" {
  value = aws_iam_role.transcoding_service_role.arn
}

output "transcoding_service_profile_name" {
  value = aws_iam_instance_profile.transcoding_service_profile.name
}
```

### Security Considerations:
1. **Least Privilege**: The policy attached to the role grants only the necessary permissions (`s3:GetObject` and `s3:ListBucket`) to read from the specified S3 bucket.
2. **Assume Role Policy**: The `assume_role_policy` restricts the service that can assume this role to `ec2.amazonaws.com`, limiting the risk of unauthorized access.
3. **Use of Instance Profile**: Attaching an IAM instance profile to EC2 instances allows them to use the role's permissions, following best practices for AWS authentication.

### Compliance with Security Baseline:
- Ensure that the S3 bucket has `Block public access` enabled and that access is restricted to only those who need it.
- Regularly review and rotate any credentials or keys associated with this role or used by services assuming this role.
- Consider enabling MFA delete on the S3 bucket and ensuring versioning is enabled for data recovery purposes.

Replace `"your-region"` and `"your-bucket-name"` with your actual AWS region and S3 bucket name. Adjust the policy and role configurations as necessary to fit the specifics of your security baseline and operational requirements.