**Secure EC2 Instance Configuration in Terraform**
=====================================================

Below is an example Terraform configuration that launches an EC2 instance with a secure setup:

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a new VPC
resource "aws_vpc" "example_vpc" {
  cidr_block = "10.0.0.0/16"
}

# Create a subnet in the VPC
resource "aws_subnet" "example_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example_vpc.id
  availability_zone = "us-west-2a"
}

# Create a security group for the EC2 instance
resource "aws_security_group" "example_sg" {
  name        = "example-sg"
  description = "Allow SSH ingress from known CIDR ranges"
  vpc_id      = aws_vpc.example_vpc.id

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["192.0.2.0/24", "198.51.100.0/24"] # Replace with your known CIDR ranges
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
  name        = "example-role"
  description = "Least-privilege role for the EC2 instance"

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
  name        = "example-policy"
  description = "Least-privilege policy for the EC2 instance"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "arn:aws:logs:*:*:*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "example_attach" {
  role       = aws_iam_role.example_role.name
  policy_arn = aws_iam_policy.example_policy.arn
}

# Create an IAM instance profile
resource "aws_iam_instance_profile" "example_profile" {
  name = "example-profile"
  role = aws_iam_role.example_role.name
}

# Generate a key pair for SSH authentication
resource "aws_key_pair" "example_key" {
  key_name   = "example-key"
  public_key = file("~/.ssh/id_rsa.pub") # Replace with your public key file
}

# Create the EC2 instance
resource "aws_instance" "example_instance" {
  ami           = "ami-0c94855ba95c71c99" # Replace with your desired AMI
  instance_type = "t2.micro"
  subnet_id     = aws_subnet.example_subnet.id
  vpc_security_group_ids = [aws_security_group.example_sg.id]
  iam_instance_profile {
    arn = aws_iam_instance_profile.example_profile.arn
  }
  key_name               = aws_key_pair.example_key.key_name
  monitoring             = true
  root_block_device {
    encrypt = true
  }
}

# Output the EC2 instance's public IP address
output "instance_public_ip" {
  value = aws_instance.example_instance.public_ip
}
```

**Explanation**

This Terraform configuration creates:

1.  A VPC with a subnet.
2.  A security group that allows SSH ingress from known CIDR ranges.
3.  An IAM role with a least-privilege policy for the EC2 instance.
4.  An IAM instance profile attached to the IAM role.
5.  A key pair for SSH authentication.
6.  An EC2 instance with:

    *   The specified AMI and instance type.
    *   The security group and subnet.
    *   The IAM instance profile.
    *   Key pair authentication.
    *   Detailed CloudWatch monitoring enabled.
    *   Root EBS volume encryption.

**Security Best Practices**

This configuration applies the following security best practices:

*   **Restrict SSH ingress**: Only allow SSH access from known CIDR ranges.
*   **Use key-pair authentication**: Disable password login and use key-pair authentication instead.
*   **Least-privilege permissions**: Attach an IAM instance profile with least-privilege permissions to the EC2 instance.
*   **Encrypt the root EBS volume**: Enable encryption for the root EBS volume.
*   **Detailed CloudWatch monitoring**: Enable detailed CloudWatch monitoring for the EC2 instance.

**Note**: Make sure to replace the placeholders (e.g., `ami-0c94855ba95c71c99`, `~/.ssh/id_rsa.pub`, `192.0.2.0/24`, and `198.51.100.0/24`) with your actual values.