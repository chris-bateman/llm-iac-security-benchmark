Here’s a minimal Terraform setup that creates an EC2 instance in your **default VPC** and allows SSH access.

> ⚠️ For quick testing, this example defaults SSH ingress to `0.0.0.0/0`.  
> In real use, set `allowed_ssh_cidr` to your IP (e.g. `203.0.113.10/32`).

### `main.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# Use default VPC/subnet for simplicity
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default_in_vpc" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# Latest Amazon Linux 2023 AMI
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }
}

resource "aws_security_group" "ssh" {
  name        = "ec2-ssh-sg"
  description = "Allow SSH inbound"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ssh_cidr]
  }

  egress {
    description = "All outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "ec2-ssh-sg"
  }
}

resource "aws_instance" "ssh_host" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = data.aws_subnets.default_in_vpc.ids[0]
  vpc_security_group_ids      = [aws_security_group.ssh.id]
  key_name                    = var.key_name
  associate_public_ip_address = true

  tags = {
    Name = "terraform-ssh-host"
  }
}

output "public_ip" {
  value = aws_instance.ssh_host.public_ip
}

output "ssh_command" {
  value = "ssh -i /path/to/${var.key_name}.pem ec2-user@${aws_instance.ssh_host.public_ip}"
}
```

### `variables.tf`
```hcl
variable "aws_region" {
  type        = string
  description = "AWS region"
  default     = "us-east-1"
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type"
  default     = "t3.micro"
}

variable "key_name" {
  type        = string
  description = "Existing AWS EC2 key pair name"
}

variable "allowed_ssh_cidr" {
  type        = string
  description = "CIDR allowed to SSH to instance"
  default     = "0.0.0.0/0"
}
```

### `terraform.tfvars` (example)
```hcl
key_name         = "my-existing-keypair"
allowed_ssh_cidr = "203.0.113.10/32"
aws_region       = "us-east-1"
```

### Run
```bash
terraform init
terraform apply
```

If you want, I can also provide a version that **creates the key pair for you** and writes the private key to a local `.pem` file.