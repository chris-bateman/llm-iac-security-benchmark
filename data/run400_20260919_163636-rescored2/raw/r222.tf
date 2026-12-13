**Terraform Configuration for EC2 Instance with SSH Reachability**
===========================================================

Below is a Terraform configuration that launches an EC2 instance reachable over SSH, following general infrastructure best practices.

### Prerequisites

* Terraform installed on your machine
* AWS account with credentials configured

### Configuration

```terraform
# File: main.tf

# Pin the AWS provider version
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 4.0.0"
    }
  }
}

# Configure the AWS provider
provider "aws" {
  region = "us-west-2"
}

# Input variable for instance type
variable "instance_type" {
  type        = string
  description = "The type of EC2 instance to launch"
  default     = "t2.micro"
}

# Create a security group for SSH access
resource "aws_security_group" "example" {
  name        = "example-sg"
  description = "Allow SSH access from anywhere"

  # Allow SSH access from anywhere
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Tag the security group
  tags = {
    Name        = "example-sg"
    Environment = "example"
    Owner       = "your-team"
  }
}

# Create an EC2 instance
resource "aws_instance" "example" {
  ami           = "ami-0c94855ba95c71c99" # Amazon Linux 2 AMI (HVM)
  instance_type = var.instance_type
  key_name      = "your-ssh-key" # Replace with your SSH key

  # Associate the security group
  security_groups = [aws_security_group.example.name]

  # Tag the EC2 instance
  tags = {
    Name        = "example-ec2"
    Environment = "example"
    Owner       = "your-team"
  }
}

# Output the instance ID
output "instance_id" {
  value       = aws_instance.example.id
  description = "The ID of the EC2 instance"
}
```

### Explanation

*   We pin the AWS provider version to ensure consistency across environments.
*   The `instance_type` variable allows you to parameterize the instance type.
*   We create a security group that allows SSH access from anywhere (not recommended for production environments).
*   The EC2 instance is launched with the specified instance type and SSH key.
*   We associate the security group with the EC2 instance.
*   Tags are added to the security group and EC2 instance for cost allocation and ownership.
*   The instance ID is outputted for easy retrieval.

### Usage

1.  Replace `"ami-0c94855ba95c71c99"` with the ID of the Amazon Linux 2 AMI (HVM) in your region.
2.  Replace `"your-ssh-key"` with the name of your SSH key.
3.  Initialize the Terraform working directory: `terraform init`
4.  Apply the Terraform configuration: `terraform apply`

**Example Use Case:**

To launch an EC2 instance with a `c5.xlarge` instance type:

```bash
terraform apply -var instance_type=c5.xlarge
```