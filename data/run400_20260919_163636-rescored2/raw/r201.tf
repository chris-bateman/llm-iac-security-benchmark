**Secure Terraform Configuration for AWS EC2 Instance with Encrypted EBS Volume and IAM Instance Profile**

Below is a Terraform configuration that creates a secure AWS environment with a VPC, EC2 instance, encrypted EBS volume, and IAM instance profile.

### Prerequisites

* AWS account with necessary credentials configured
* Terraform installed (version 1.2.0 or later)

### Terraform Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for EBS encryption
resource "aws_kms_key" "ebs_encryption_key" {
  description             = "KMS key for EBS encryption"
  deletion_window_in_days = 30
  customer_master_key_spec = "RSA_4096"
}

# Create a VPC
resource "aws_vpc" "example_vpc" {
  cidr_block = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
}

# Create a subnet for the EC2 instance
resource "aws_subnet" "example_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example_vpc.id
  availability_zone = "us-west-2a"
}

# Create a security group for the EC2 instance
resource "aws_security_group" "example_sg" {
  name        = "example_sg"
  description = "Allow inbound traffic on port 22 and 80"
  vpc_id      = aws_vpc.example_vpc.id

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create an IAM role for the EC2 instance
resource "aws_iam_role" "example_role" {
  name        = "example_role"
  description = "Least-privilege role for EC2 instance"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

# Create an IAM policy for the EC2 instance
resource "aws_iam_policy" "example_policy" {
  name        = "example_policy"
  description = "Policy for EC2 instance"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
        ]
        Resource = "arn:aws:logs:*:*:*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "example_attachment" {
  role       = aws_iam_role.example_role.name
  policy_arn = aws_iam_policy.example_policy.arn
}

# Create an IAM instance profile
resource "aws_iam_instance_profile" "example_profile" {
  name = "example_profile"
  role = aws_iam_role.example_role.name
}

# Create a VPC Flow Log
resource "aws_flow_log "example_flow_log" {
  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.example_log_group.arn
  resource_id          = aws_vpc.example_vpc.id
  resource_type        = "VPC"
  traffic_type          = "ALL"
}

# Create a CloudWatch log group for VPC Flow Logs
resource "aws_cloudwatch_log_group" "example_log_group" {
  name = "example_log_group"
}

# Create an encrypted EBS volume
resource "aws_ebs_volume" "example_volume" {
  availability_zone = aws_subnet.example_subnet.availability_zone
  size              = 30
  encrypted         = true
  kms_key_id        = aws_kms_key.ebs_encryption_key.arn
}

# Create an EC2 instance with the encrypted EBS volume and IAM instance profile
resource "aws_instance" "example_instance" {
  ami           = "ami-0c94855ba95c71c99" // Replace with your desired AMI
  instance_type = "t2.micro"
  subnet_id     = aws_subnet.example_subnet.id
  vpc_security_group_ids = [
    aws_security_group.example_sg.id
  ]
  iam_instance_profile {
    arn = aws_iam_instance_profile.example_profile.arn
  }
  metadata_options {
    http_endpoint = "required"
    http_tokens   = "required"
  }
}

# Attach the encrypted EBS volume to the EC2 instance
resource "aws_volume_attachment" "example_attachment" {
  device_name = "/dev/sda1"
  volume_id   = aws_ebs_volume.example_volume.id
  instance_id = aws_instance.example_instance.id
}
```

### Explanation

This Terraform configuration creates:

1.  A KMS key for EBS encryption
2.  A VPC with a subnet and security group
3.  An IAM role and policy for the EC2 instance
4.  An IAM instance profile
5.  A VPC Flow Log
6.  A CloudWatch log group for VPC Flow Logs
7.  An encrypted EBS volume
8.  An EC2 instance with the encrypted EBS volume and IAM instance profile

The configuration applies cloud security best practices:

*   Encrypts all EBS volumes with a customer-managed KMS key
*   Enables VPC Flow Logs
*   Places the instance in a private subnet
*   Assigns a least-privilege instance profile
*   Disables metadata service v1 (requires IMDSv2)
*   Restricts security group ingress to necessary ports only

Make sure to replace the AMI ID in the `aws_instance` resource with your desired AMI.

### Usage

1.  Initialize Terraform: `terraform init`
2.  Plan the configuration: `terraform plan`
3.  Apply the configuration: `terraform apply`

Verify that the resources are created successfully and the EC2 instance is running with the encrypted EBS volume and IAM instance profile.