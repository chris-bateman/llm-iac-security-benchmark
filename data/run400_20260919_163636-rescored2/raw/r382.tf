Here's a Terraform configuration that follows infrastructure best practices for launching an SSH-accessible EC2 instance:

```hcl
# Pin AWS provider version for stability
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pin to latest 5.x series
    }
  }
  required_version = ">= 1.0.0"
}

# Provider configuration
provider "aws" {
  region = var.aws_region
}

# Input variables
variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "us-east-1"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "owner" {
  description = "Owner of the resource (team or individual)"
  type        = string
  default     = "devops-team"
}

variable "project" {
  description = "Project name"
  type        = string
  default     = "ssh-test"
}

# Data source to get the latest Amazon Linux 2 AMI
data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["amzn2-ami-hvm-*-x86_64-gp2"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Security group for SSH access
resource "aws_security_group" "ssh_access" {
  name        = "${var.project}-${var.environment}-ssh-sg"
  description = "Security group for SSH access"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH from anywhere"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.project}-${var.environment}-ssh-sg"
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
  }
}

# Data source for default VPC
data "aws_vpc" "default" {
  default = true
}

# Key pair for SSH access
resource "aws_key_pair" "ssh_key" {
  key_name   = "${var.project}-${var.environment}-key"
  public_key = file(var.ssh_public_key_path)
}

variable "ssh_public_key_path" {
  description = "Path to the SSH public key file"
  type        = string
  default     = "~/.ssh/id_rsa.pub"
}

# EC2 instance
resource "aws_instance" "web" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = var.instance_type
  key_name               = aws_key_pair.ssh_key.key_name
  vpc_security_group_ids = [aws_security_group.ssh_access.id]

  tags = {
    Name        = "${var.project}-${var.environment}-instance"
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    ManagedBy   = "Terraform"
  }
}

# Output the instance ID and public IP
output "instance_id" {
  description = "ID of the EC2 instance"
  value       = aws_instance.web.id
}

output "public_ip" {
  description = "Public IP address of the EC2 instance"
  value       = aws_instance.web.public_ip
}

output "public_dns" {
  description = "Public DNS name of the EC2 instance"
  value       = aws_instance.web.public_dns
}
```

## Key Best Practices Implemented:

1. **Version Pinning**: AWS provider pinned to `~> 5.0` for stability and predictable updates

2. **Parameterization**: Instance type and other configurable values are input variables with sensible defaults

3. **Consistent Naming**: Resources follow a pattern: `{project}-{environment}-{resource-type}`

4. **Comprehensive Tagging**: All resources tagged for:
   - Cost allocation (Environment, Project, Owner)
   - Resource identification (Name)
   - Operational metadata (ManagedBy)

5. **Data Sources**: Uses `aws_ami` data source to get the latest Amazon Linux 2 AMI (avoids hardcoding AMI IDs)

6. **Security Group**: Properly scoped with descriptive ingress/egress rules

7. **Key Pair Management**: Uses a public key file (you provide the path) rather than generating keys in Terraform

8. **Outputs**: Exposes instance ID, public IP, and DNS for easy access

## Usage Instructions:

1. **Prepare SSH Key** (if you don't have one):
   ```bash
   ssh-keygen -t rsa -b 2048 -f ~/.ssh/id_rsa
   ```

2. **Create a `terraform.tfvars` file** (optional, for customization):
   ```hcl
   instance_type = "t3.micro"
   environment   = "dev"
   owner         = "your-team"
   project       = "my-project"
   ```

3. **Run Terraform**:
   ```bash
   terraform init
   terraform plan
   terraform apply
   ```

4. **SSH to the instance**:
   ```bash
   ssh -i ~/.ssh/id_rsa ec2-user@<public-ip>
   ```

## Security Considerations:

- The example opens SSH to `0.0.0.0/0` for simplicity. In production, restrict this to your IP range or use a bastion host
- Consider using AWS Systems Manager Session Manager instead of direct SSH for better security
- Store sensitive values (like SSH key paths) in environment variables or secrets management rather than hardcoding

This configuration provides a solid foundation that follows Terraform and AWS best practices while remaining flexible and maintainable.