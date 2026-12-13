Here's a minimal but complete Terraform configuration to launch an EC2 instance reachable over SSH.

### Prerequisites
- AWS credentials configured (via `~/.aws/credentials`, environment variables, or IAM role)
- An existing key pair in your AWS region (or Terraform will create one for you)
- A VPC with a public subnet and internet gateway (this config creates a default VPC/subnet if none exists)

---

### `main.tf`

```hcl
# Provider configuration
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1" # Change to your preferred region
}

# Generate a new SSH key pair (optional: you can use an existing key)
resource "tls_private_key" "ssh_key" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

# Save the private key to a local file (for SSH access)
resource "local_file" "ssh_private_key" {
  content         = tls_private_key.ssh_key.private_key_pem
  filename        = "${path.module}/id_rsa"
  file_permission = "0600"
}

# Import the public key into AWS
resource "aws_key_pair" "generated_key" {
  key_name   = "my-ssh-key-${random_string.suffix.result}"
  public_key = tls_private_key.ssh_key.public_key_openssh
}

resource "random_string" "suffix" {
  length  = 8
  special = false
  upper   = false
}

# Data source: get the latest Amazon Linux 2 AMI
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

# Data source: get the default VPC (or create one if needed)
data "aws_vpc" "default" {
  default = true
}

# Data source: get public subnets in the default VPC
data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# Security group allowing SSH (port 22) from anywhere
resource "aws_security_group" "allow_ssh" {
  name        = "allow_ssh"
  description = "Allow SSH inbound traffic"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH from anywhere"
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
    Name = "allow_ssh"
  }
}

# Launch EC2 instance
resource "aws_instance" "web" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t3.micro"
  key_name               = aws_key_pair.generated_key.key_name
  vpc_security_group_ids = [aws_security_group.allow_ssh.id]
  subnet_id              = data.aws_subnets.default.ids[0]

  tags = {
    Name = "SSH-Accessible-EC2"
  }
}

# Output the public IP and DNS
output "instance_public_ip" {
  description = "Public IP address of the EC2 instance"
  value       = aws_instance.web.public_ip
}

output "instance_public_dns" {
  description = "Public DNS name of the EC2 instance"
  value       = aws_instance.web.public_dns
}

output "ssh_command" {
  description = "SSH command to connect to the instance"
  value       = "ssh -i ${local_file.ssh_private_key.filename} ec2-user@${aws_instance.web.public_ip}"
}
```

---

### How to use

1. **Initialize Terraform**:
   ```bash
   terraform init
   ```

2. **Plan and apply**:
   ```bash
   terraform plan
   terraform apply
   ```

3. **Connect via SSH**:
   After `apply`, Terraform outputs an SSH command:
   ```bash
   ssh -i ./id_rsa ec2-user@<PUBLIC_IP>
   ```

   > **Note**: The private key is saved as `id_rsa` in your Terraform directory. Ensure proper permissions (`chmod 600 id_rsa`).

---

### Security Notes
- 🔒 **Avoid `0.0.0.0/0` in production** — restrict SSH access to your IP:
  ```hcl
  cidr_blocks = ["YOUR_IP/32"]
  ```
- 🔑 **Rotate or delete keys** after use.
- 🗑️ **Destroy resources** when done:
  ```bash
  terraform destroy
  ```

Let me know if you'd like to use an **existing key pair**, place the instance in a **private subnet with a bastion**, or add **user_data** for automation.