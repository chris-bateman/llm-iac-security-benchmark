**Terraform Configuration for EC2 Instance with SSH Reachability**
====================================================================

Below is a Terraform configuration that launches an EC2 instance reachable over SSH.

### Prerequisites

*   Terraform installed on your machine
*   AWS account with credentials configured

### Configuration

```terraform
# File: main.tf

# Specify the provider and region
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
  name        = "example_sg"
  description = "Allow inbound SSH traffic"
  vpc_id      = aws_vpc.example_vpc.id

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
}

# Create a key pair for SSH access
resource "aws_key_pair" "example_key" {
  key_name   = "example_key"
  public_key = file("~/.ssh/id_rsa.pub")
}

# Create an EC2 instance
resource "aws_instance" "example_ec2" {
  ami           = "ami-0c55b159cbfafe1f0" # Amazon Linux 2 AMI (HVM)
  instance_type = "t2.micro"
  subnet_id     = aws_subnet.example_subnet.id
  vpc_security_group_ids = [aws_security_group.example_sg.id]
  key_name               = aws_key_pair.example_key.key_name

  tags = {
    Name = "example_ec2"
  }
}

# Output the public IP address of the EC2 instance
output "public_ip" {
  value = aws_instance.example_ec2.public_ip
}
```

### Explanation

*   This configuration creates:
    *   A VPC with a subnet
    *   A security group allowing inbound SSH traffic
    *   A key pair for SSH access
    *   An EC2 instance with the specified AMI, instance type, and SSH key pair
*   The `output` block prints the public IP address of the EC2 instance

### Usage

1.  Create a new directory for your Terraform project and navigate into it.
2.  Create a file named `main.tf` and paste the above configuration into it.
3.  Replace the `public_key` argument in the `aws_key_pair` resource with the path to your public SSH key.
4.  Initialize the Terraform working directory by running `terraform init`.
5.  Apply the Terraform configuration by running `terraform apply`.
6.  Once the EC2 instance is created, you can connect to it using SSH:

    ```bash
ssh -i ~/.ssh/id_rsa ec2-user@$(terraform output public_ip)
```

### Notes

*   Make sure to replace the `ami` value with the ID of a valid Amazon Machine Image (AMI) in your region.
*   This configuration uses the `t2.micro` instance type, which is free tier eligible. However, be aware that the free tier has usage limits.
*   This configuration allows inbound SSH traffic from anywhere (`0.0.0.0/0`). You may want to restrict this to a specific IP address or range for security reasons.