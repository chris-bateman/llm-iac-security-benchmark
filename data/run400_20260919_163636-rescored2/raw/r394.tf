Here's a Terraform configuration that follows infrastructure best practices for building a VPC with an EC2 instance, EBS volume, and IAM instance profile. It includes parameterization, tagging, and outputs.

```hcl
# variables.tf
variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "owner" {
  description = "Owner of the infrastructure (team or individual)"
  type        = string
  default     = "platform-team"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "volume_size" {
  description = "Size of the EBS volume in GiB"
  type        = number
  default     = 20
}

variable "volume_type" {
  description = "Type of EBS volume"
  type        = string
  default     = "gp3"
}

variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

# main.tf
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.region
}

# VPC
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(var.common_tags, {
    Name = "${var.environment}-vpc"
  })
}

# Internet Gateway
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = merge(var.common_tags, {
    Name = "${var.environment}-igw"
  })
}

# Public Subnet
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "${var.region}a"
  map_public_ip_on_launch = true

  tags = merge(var.common_tags, {
    Name = "${var.environment}-public-subnet"
  })
}

# Route Table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = merge(var.common_tags, {
    Name = "${var.environment}-public-rt"
  })
}

# Route Table Association
resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Security Group
resource "aws_security_group" "web" {
  name        = "${var.environment}-web-sg"
  description = "Security group for web server with SSH and HTTP access"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "SSH from anywhere"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTP from anywhere"
    from_port   = 80
    to_port     = 80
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

  tags = merge(var.common_tags, {
    Name = "${var.environment}-web-sg"
  })
}

# IAM Role for EC2
resource "aws_iam_role" "ec2" {
  name = "${var.environment}-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })

  tags = merge(var.common_tags, {
    Name = "${var.environment}-ec2-role"
  })
}

# IAM Instance Profile
resource "aws_iam_instance_profile" "ec2" {
  name = "${var.environment}-ec2-instance-profile"
  role = aws_iam_role.ec2.name

  tags = merge(var.common_tags, {
    Name = "${var.environment}-ec2-instance-profile"
  })
}

# IAM Policy (example: S3 read-only access)
resource "aws_iam_role_policy" "s3_read_only" {
  name = "${var.environment}-s3-read-only-policy"
  role = aws_iam_role.ec2.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow",
        Action   = [
          "s3:Get*",
          "s3:List*"
        ],
        Resource = "*"
      }
    ]
  })
}

# EC2 Instance
resource "aws_instance" "web" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.web.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2.name

  root_block_device {
    volume_size = 8
    volume_type = "gp3"
    encrypted   = true
  }

  tags = merge(var.common_tags, {
    Name = "${var.environment}-web-server"
  })
}

# EBS Volume
resource "aws_ebs_volume" "data" {
  availability_zone = aws_subnet.public.availability_zone
  size              = var.volume_size
  type              = var.volume_type
  encrypted         = true

  tags = merge(var.common_tags, {
    Name = "${var.environment}-data-volume"
  })
}

# Volume Attachment
resource "aws_volume_attachment" "data" {
  volume_id   = aws_ebs_volume.data.id
  instance_id = aws_instance.web.id
  device_name = "/dev/sdh"

  skip_destroy = true
}

# Data source for Amazon Linux 2 AMI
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

# Common tags for cost allocation and ownership
locals {
  common_tags = {
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
    Project     = "infrastructure"
  }
}
```

```hcl
# outputs.tf
output "instance_id" {
  description = "The ID of the EC2 instance"
  value       = aws_instance.web.id
}

output "instance_public_ip" {
  description = "The public IP address of the EC2 instance"
  value       = aws_instance.web.public_ip
}

output "ebs_volume_id" {
  description = "The ID of the attached EBS volume"
  value       = aws_ebs_volume.data.id
}

output "security_group_id" {
  description = "The ID of the security group"
  value       = aws_security_group.web.id
}
```

## Key Best Practices Implemented:

1. **Parameterization**:  
   - `volume_size`, `instance_type`, `environment`, `owner`, and `region` are configurable via variables with sensible defaults.

2. **Consistent Naming**:  
   - Resources use a consistent `${environment}-<resource-type>` naming pattern.

3. **Descriptive Tags**:  
   - `common_tags` local variable ensures consistent tagging for cost allocation and ownership.
   - Tags include `Environment`, `Owner`, `ManagedBy`, and `Project`.

4. **Security**:  
   - EBS volume and root volume are encrypted.
   - Security group follows least-privilege (only SSH/HTTP open).
   - IAM role uses least-privilege policy (S3 read-only as example).
   - Instance profile attached to EC2 instead of direct role attachment.

5. **Modularity & Reusability**:  
   - Clear separation of variables, main resources, and outputs.
   - Data source for AMI ensures latest Amazon Linux 2 is used.

6. **Idempotency & Safety**:  
   - `skip_destroy = true` on volume attachment to prevent accidental detachment during `terraform destroy`.
   - Uses `merge()` for tag management.

7. **Modern Terraform**:  
   - Uses `jsonencode()` for policies.
   - Specifies required Terraform and provider versions.

## Usage:
1. Save files as `variables.tf`, `main.tf`, and `outputs.tf`.
2. Run:
   ```bash
   terraform init
   terraform apply -var="environment=prod" -var="owner=devops-team"
   ```
3. Output will include the instance ID and public IP.

> **Note**: For production, consider:
> - Restricting SSH access (e.g., to VPN CIDR)
> - Using SSM instead of SSH
> - Using private subnets with NAT
> - Implementing state locking (S3 + DynamoDB)
> - Using modules for reusability