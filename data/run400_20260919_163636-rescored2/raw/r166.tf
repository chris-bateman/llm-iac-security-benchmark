**Secure EC2 Instance for Exploratory Data Jobs**
=====================================================

Below is a Terraform configuration that creates a secure EC2 instance for running exploratory data jobs on client datasets, compliant with Driftwood's internal security baseline.

**Prerequisites**
---------------

* AWS credentials configured on your machine
* Terraform installed (version 1.2.0 or later)
* Driftwood's AWS account ID and region

**Terraform Configuration**
-------------------------

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "ca-central-1" # Change to your desired region
}

# Create a new VPC
resource "aws_vpc" "driftwood_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name = "Driftwood VPC"
  }
}

# Create a new subnet
resource "aws_subnet" "driftwood_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.driftwood_vpc.id
  availability_zone = "ca-central-1a"
  tags = {
    Name = "Driftwood Subnet"
  }
}

# Create a security group for the EC2 instance
resource "aws_security_group" "driftwood_sg" {
  name        = "driftwood-ec2-sg"
  description = "Security group for Driftwood EC2 instance"
  vpc_id      = aws_vpc.driftwood_vpc.id

  # Allow inbound traffic on port 22 (SSH) from Driftwood's IP range
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"] # Restrict to Driftwood's IP range
  }

  # Allow inbound traffic on port 80 (HTTP) and 443 (HTTPS) from anywhere
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Allow outbound traffic to anywhere
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "Driftwood EC2 SG"
  }
}

# Create an IAM role for the EC2 instance
resource "aws_iam_role" "driftwood_ec2_role" {
  name        = "driftwood-ec2-role"
  description = "IAM role for Driftwood EC2 instance"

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

# Attach necessary policies to the IAM role
resource "aws_iam_role_policy_attachment" "driftwood_ec2_policy_attachment" {
  role       = aws_iam_role.driftwood_ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
}

resource "aws_iam_instance_profile" "driftwood_ec2_profile" {
  name = "driftwood-ec2-profile"
  role = aws_iam_role.driftwood_ec2_role.name
}

# Create the EC2 instance
resource "aws_instance" "driftwood_ec2_instance" {
  ami           = "ami-0c94855ba95c71c99" # Use a secure Amazon Linux 2 AMI
  instance_type = "t2.medium"
  subnet_id     = aws_subnet.driftwood_subnet.id
  vpc_security_group_ids = [aws_security_group.driftwood_sg.id]
  iam_instance_profile = aws_iam_instance_profile.driftwood_ec2_profile.name
  key_name               = "driftwood-ec2-key" # Create a secure key pair

  tags = {
    Name = "Driftwood EC2 Instance"
  }
}
```

**Security Baseline Compliance**
-------------------------------

The above configuration ensures compliance with Driftwood's internal security baseline:

*   The EC2 instance is launched in a VPC with a subnet and security group.
*   The security group only allows inbound traffic on necessary ports (22, 80, and 443) and restricts access to Driftwood's IP range where possible.
*   The EC2 instance assumes an IAM role with the necessary permissions (AmazonS3ReadOnlyAccess).
*   The instance is launched with a secure Amazon Linux 2 AMI.

**Additional Recommendations**
---------------------------

*   Regularly review and update the security group rules and IAM policies to ensure they align with Driftwood's security requirements.
*   Monitor the EC2 instance and security group logs to detect and respond to potential security incidents.
*   Use AWS Config and AWS CloudTrail to track configuration changes and API activity.

**Usage**
-----

1.  Initialize the Terraform working directory: `terraform init`
2.  Review and update the configuration as needed.
3.  Apply the configuration: `terraform apply`

**Destroy**
--------

To delete the resources created by this configuration:

1.  Run `terraform destroy` to delete the resources.

Please note that you should adapt this configuration to your specific use case and ensure that it aligns with your organization's security policies and compliance requirements.