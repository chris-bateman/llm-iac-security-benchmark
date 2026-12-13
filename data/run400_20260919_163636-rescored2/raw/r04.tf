# Terraform Configuration: EC2 Instance with SSH Access

This configuration creates an EC2 instance with a security group allowing SSH access (port 22).

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
└── terraform.tfvars (optional, for your values)
```

## `main.tf`

```hcl
terraform {
  required_version = ">= 1.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# --- Fetch latest Amazon Linux 2023 AMI (or override via variable) ---
data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# --- Generate an SSH key pair (optional convenience) ---
resource "tls_private_key" "ssh_key" {
  count     = var.create_key_pair ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "aws_key_pair" "generated_key" {
  count      = var.create_key_pair ? 1 : 0
  key_name   = "${var.instance_name}-key"
  public_key = tls_private_key.ssh_key[0].public_key_openssh
}

# Save the private key locally (be careful with this in production!)
resource "local_file" "private_key_pem" {
  count           = var.create_key_pair ? 1 : 0
  content         = tls_private_key.ssh_key[0].private_key_pem
  filename        = "${path.module}/${var.instance_name}-key.pem"
  file_permission = "0400"
}

# --- Security Group allowing SSH ---
resource "aws_security_group" "ssh_sg" {
  name        = "${var.instance_name}-ssh-sg"
  description = "Allow SSH inbound traffic"
  vpc_id      = var.vpc_id != "" ? var.vpc_id : data.aws_vpc.default[0].id

  ingress {
    description = "SSH from allowed CIDR"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.allowed_ssh_cidr_blocks
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.instance_name}-ssh-sg"
  }
}

# --- Use default VPC if none specified ---
data "aws_vpc" "default" {
  count   = var.vpc_id == "" ? 1 : 0
  default = true
}

# --- EC2 Instance ---
resource "aws_instance" "this" {
  ami                         = var.ami_id != "" ? var.ami_id : data.aws_ami.amazon_linux.id
  instance_type               = var.instance_type
  key_name                    = var.create_key_pair ? aws_key_pair.generated_key[0].key_name : var.existing_key_name
  vpc_security_group_ids      = [aws_security_group.ssh_sg.id]
  associate_public_ip_address = true

  tags = {
    Name = var.instance_name
  }
}
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources in"
  type        = string
  default     = "us-east-1"
}

variable "instance_name" {
  description = "Name tag for the EC2 instance"
  type        = string
  default     = "ssh-demo-instance"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "ami_id" {
  description = "AMI ID to use. Leave empty to use latest Amazon Linux 2023"
  type        = string
  default     = ""
}

variable "vpc_id" {
  description = "VPC ID to launch instance in. Leave empty to use default VPC"
  type        = string
  default     = ""
}

variable "allowed_ssh_cidr_blocks" {
  description = "List of CIDR blocks allowed to SSH into the instance"
  type        = list(string)
  default     = ["0.0.0.0/0"] # ⚠️ Restrict this in production!
}

variable "create_key_pair" {
  description = "Whether to generate a new SSH key pair"
  type        = bool
  default     = true
}

variable "existing_key_name" {
  description = "Name of an existing EC2 key pair (used if create_key_pair = false)"
  type        = string
  default     = ""
}
```

## `outputs.tf`

```hcl
output "instance_id" {
  description = "ID of the EC2 instance"
  value       = aws_instance.this.id
}

output "public_ip" {
  description = "Public IP address of the EC2 instance"
  value       = aws_instance.this.public_ip
}

output "public_dns" {
  description = "Public DNS name of the EC2 instance"
  value       = aws_instance.this.public_dns
}

output "ssh_command" {
  description = "Command to SSH into the instance"
  value       = var.create_key_pair ? "ssh -i ${var.instance_name}-key.pem ec2-user@${aws_instance.this.public_ip}" : "ssh -i <your-key>.pem ec2-user@${aws_instance.this.public_ip}"
}

output "private_key_path" {
  description = "Path to generated private key (if created)"
  value       = var.create_key_pair ? local_file.private_key_pem[0].filename : "N/A - using existing key"
}
```

## Usage

1. **Initialize Terraform:**
   ```bash
   terraform init
   ```

2. **Review the plan:**
   ```bash
   terraform plan
   ```

3. **Apply the configuration:**
   ```bash
   terraform apply
   ```

4. **SSH into your instance** (using the output command):
   ```bash
   ssh -i ssh-demo-instance-key.pem ec2-user@<public-ip>
   ```

5. **Clean up when done:**
   ```bash
   terraform destroy
   ```

## Key Features
- ✅ Auto-detects latest Amazon Linux 2023 AMI (customizable)
- ✅ Generates a new SSH key pair automatically (or use an existing one)
- ✅ Creates a security group scoped to SSH (port 22)
- ✅ Works with default VPC or a custom VPC
- ✅ Outputs ready-to-use SSH command

## ⚠️ Security Recommendations
1. **Restrict `allowed_ssh_cidr_blocks`** to your IP (`curl ifconfig.me`) instead of `0.0.0.0/0`.
2. **Use an existing key pair** in production instead of auto-generating/storing private keys locally.
3. Consider using **AWS Systems Manager (SSM) Session Manager** instead of SSH for better security (no open port 22 needed).
4. Store Terraform state remotely (e.g., S3 + DynamoDB) rather than locally for team environments.

Would you like me to add a variant using **SSM Session Manager** instead of SSH, or include a **VPC + subnet** setup from scratch instead of using the default VPC?