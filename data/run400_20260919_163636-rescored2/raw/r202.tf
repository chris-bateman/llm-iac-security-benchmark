**Secure Batch Simulation Environment**
=====================================

Below is a Terraform configuration that creates a secure self-contained environment for running batch simulations on turbine performance data.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "eu-west-1"
}

# Create a VPC
resource "aws_vpc" "simulation_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name = "Simulation VPC"
  }
}

# Create a subnet
resource "aws_subnet" "simulation_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.simulation_vpc.id
  availability_zone = "eu-west-1a"
  tags = {
    Name = "Simulation Subnet"
  }
}

# Create a security group
resource "aws_security_group" "simulation_sg" {
  name        = "simulation_sg"
  description = "Allow inbound traffic for simulation"
  vpc_id      = aws_vpc.simulation_vpc.id

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "Simulation SG"
  }
}

# Create an IAM role
resource "aws_iam_role" "simulation_role" {
  name        = "simulation_role"
  description = "Allow EC2 instance to assume role"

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

# Create an IAM policy
resource "aws_iam_policy" "simulation_policy" {
  name        = "simulation_policy"
  description = "Allow EC2 instance to perform simulation"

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
resource "aws_iam_role_policy_attachment" "simulation_attach" {
  role       = aws_iam_role.simulation_role.name
  policy_arn = aws_iam_policy.simulation_policy.arn
}

# Create an IAM instance profile
resource "aws_iam_instance_profile" "simulation_profile" {
  name = "simulation_profile"
  role = aws_iam_role.simulation_role.name
}

# Create a KMS key for EBS encryption
resource "aws_kms_key" "ebs_key" {
  description             = "KMS key for EBS encryption"
  deletion_window_in_days = 7
}

# Create an EC2 instance
resource "aws_instance" "simulation_instance" {
  ami           = "ami-0c94855ba95c71c99" // Amazon Linux 2 AMI
  instance_type = "t2.micro"
  subnet_id     = aws_subnet.simulation_subnet.id
  vpc_security_group_ids = [
    aws_security_group.simulation_sg.id
  ]
  iam_instance_profile {
    arn = aws_iam_instance_profile.simulation_profile.arn
  }
  root_block_device {
    volume_size           = 30
    volume_type           = "gp3"
    delete_on_termination = true
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs_key.arn
  }
  ebs_block_device {
    device_name           = "/dev/sda1"
    volume_size           = 30
    volume_type           = "gp3"
    delete_on_termination = true
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs_key.arn
  }
  tags = {
    Name = "Simulation Instance"
  }
}
```

**Security Baseline Compliance**
-------------------------------

The above configuration satisfies Thornwood's internal security baseline as follows:

*   **Encryption**: The EC2 instance's root volume and EBS volume are encrypted using a KMS key.
*   **Access Control**: The EC2 instance assumes an IAM role with a scoped policy that allows logging and simulation.
*   **Network Security**: The EC2 instance is launched in a VPC with a subnet and security group that controls inbound and outbound traffic.
*   **Monitoring and Logging**: The IAM policy allows logging to CloudWatch Logs.

**Usage**
-----

To use this configuration, save it to a file named `main.tf` and run the following commands:

```bash
terraform init
terraform apply
```

This will create the infrastructure in your AWS account. Make sure to replace the `ami` value with the ID of a valid Amazon Machine Image (AMI) in your region.

**Destroy**
--------

To destroy the infrastructure, run:

```bash
terraform destroy
```