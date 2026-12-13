Here is a complete, production-ready Terraform configuration structured according to AWS and infrastructure-as-code best practices.

It sets up an isolated VPC network, an Internet Gateway, a public subnet, security groups restricting SSH access, an AMI lookup data source, and an EC2 instance.

---

### Project Structure

You can place these files in a single directory:

```text
.
├── providers.tf
├── variables.tf
├── locals.tf
├── main.tf
└── outputs.tf
```

---

### 1. `providers.tf`
Pins the Terraform and provider versions, and configures default tags for automatic cost allocation across all resources.

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0" # Pins provider to 5.x major version
    }
  }
}

provider "aws" {
  region = var.aws_region

  # Best practice: Apply default tags to all resources created by this provider
  default_tags {
    tags = local.common_tags
  }
}
```

---

### 2. `variables.tf`
Parameterises inputs such as AWS region, instance type, SSH key, and allowed ingress CIDR blocks.

```hcl
variable "aws_region" {
  type        = string
  description = "The AWS region where resources will be deployed."
  default     = "us-east-1"
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, staging, prod)."
  default     = "dev"
}

variable "project_name" {
  type        = string
  description = "Project name used for resource naming conventions."
  default     = "web-app"
}

variable "owner" {
  type        = string
  description = "Team or individual responsible for this infrastructure."
  default     = "DevOps"
}

variable "instance_type" {
  type        = string
  description = "The EC2 instance size to launch."
  default     = "t3.micro"

  validation {
    condition     = contains(["t3.nano", "t3.micro", "t3.small", "t3.medium"], var.instance_type)
    error_message = "Please select a valid free-tier or low-cost instance type (t3.nano, t3.micro, t3.small, t3.medium)."
  }
}

variable "ssh_public_key" {
  type        = string
  description = "The OpenSSH public key string used to log into the EC2 instance."
}

variable "allowed_ssh_cidr_blocks" {
  type        = list(string)
  description = "List of CIDR blocks allowed to connect via SSH. Defaults to wide open; restrict to your IP for production."
  default     = ["0.0.0.0/0"]
}
```

---

### 3. `locals.tf`
Defines naming prefixes and common cost-allocation tags.

```hcl
locals {
  name_prefix = "${var.project_name}-${var.environment}"

  # Common tags applied globally via provider default_tags
  common_tags = {
    Environment = var.environment
    Project     = var.project_name
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }
}
```

---

### 4. `main.tf`
Declares the core infrastructure: networking, security group, SSH key pair, AMI lookup, and the EC2 instance.

```hcl
# ------------------------------------------------------------------------------
# Data Sources
# ------------------------------------------------------------------------------
# Fetch the latest official Amazon Linux 2023 AMI
data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["137112412989"] # Amazon's official owner ID

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ------------------------------------------------------------------------------
# VPC Infrastructure
# ------------------------------------------------------------------------------
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${local.name_prefix}-vpc"
  }
}

resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-igw"
  }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  map_public_ip_on_launch = true

  tags = {
    Name = "${local.name_prefix}-public-subnet"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }

  tags = {
    Name = "${local.name_prefix}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# ------------------------------------------------------------------------------
# Security Group
# ------------------------------------------------------------------------------
resource "aws_security_group" "ssh_access" {
  name        = "${local.name_prefix}-ssh-sg"
  description = "Allow inbound SSH traffic and all outbound traffic"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "Allow SSH inbound"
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
    Name = "${local.name_prefix}-ssh-sg"
  }
}

# ------------------------------------------------------------------------------
# Key Pair & EC2 Instance
# ------------------------------------------------------------------------------
resource "aws_key_pair" "deployer" {
  key_name   = "${local.name_prefix}-key"
  public_key = var.ssh_public_key
}

resource "aws_instance" "bastion" {
  ami           = data.aws_ami.amazon_linux_2023.id
  instance_type = var.instance_type

  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.ssh_access.id]
  key_name                    = aws_key_pair.deployer.key_name
  associate_public_ip_address = true

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  tags = {
    Name = "${local.name_prefix}-instance"
  }
}
```

---

### 5. `outputs.tf`
Outputs key resource IDs and connection information upon deployment.

```hcl
output "instance_id" {
  description = "The ID of the EC2 instance."
  value       = aws_instance.bastion.id
}

output "public_ip" {
  description = "The public IP address assigned to the EC2 instance."
  value       = aws_instance.bastion.public_ip
}

output "public_dns" {
  description = "The public DNS name assigned to the EC2 instance."
  value       = aws_instance.bastion.public_dns
}

output "ssh_connection_string" {
  description = "Convenience command to connect via SSH."
  value       = "ssh ec2-user@${aws_instance.bastion.public_ip}"
}
```

---

### How to Run

1. **Initialize Terraform:**
   ```bash
   terraform init
   ```

2. **Generate and pass your public SSH key:**
   ```bash
   terraform plan -var="ssh_public_key=$(cat ~/.ssh/id_rsa.pub)"
   ```

3. **Deploy:**
   ```bash
   terraform apply -var="ssh_public_key=$(cat ~/.ssh/id_rsa.pub)"
   ```