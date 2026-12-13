Here's a complete Terraform configuration that creates:

- A VPC with public/private subnets, internet gateway, NAT gateway, and route tables
- An EC2 instance in a public subnet
- An encrypted EBS volume attached to the instance
- An IAM instance profile with a minimal role (you can customize the policy)

Save this as `main.tf` and run `terraform init && terraform apply`.

```hcl
# Provider configuration
provider "aws" {
  region = "us-east-1"
}

# ==========================================
# 1. VPC Infrastructure
# ==========================================

# VPC
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "main-vpc"
  }
}

# Internet Gateway
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "main-igw"
  }
}

# Public Subnet
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "us-east-1a"
  map_public_ip_on_launch = true

  tags = {
    Name = "public-subnet"
  }
}

# Private Subnet
resource "aws_subnet" "private" {
  vpc_id     = aws_vpc.main.id
  cidr_block = "10.0.2.0/24"
  availability_zone = "us-east-1b"

  tags = {
    Name = "private-subnet"
  }
}

# Route Table for Public Subnet
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "public-rt"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Elastic IP for NAT Gateway
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "nat-eip"
  }
}

# NAT Gateway (in public subnet)
resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id

  tags = {
    Name = "main-nat-gw"
  }

  depends_on = [aws_internet_gateway.main]
}

# Route Table for Private Subnet
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = {
    Name = "private-rt"
  }
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# Security Group for EC2 Instance
resource "aws_security_group" "web" {
  name        = "web-sg"
  description = "Allow SSH and HTTP traffic"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "SSH"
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
    Name = "web-sg"
  }
}

# ==========================================
# 2. IAM Role & Instance Profile
# ==========================================

# IAM Role for EC2
resource "aws_iam_role" "ec2_role" {
  name = "ec2-instance-role"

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
}

# Attach a minimal policy (example: S3 read-only access)
resource "aws_iam_role_policy_attachment" "s3_readonly" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
}

# IAM Instance Profile
resource "aws_iam_instance_profile" "ec2_profile" {
  name = "ec2-instance-profile"
  role = aws_iam_role.ec2_role.name
}

# ==========================================
# 3. EC2 Instance with Encrypted EBS Volume
# ==========================================

# Data key for encryption (optional: Terraform can auto-generate KMS key)
resource "aws_kms_key" "ebs" {
  description         = "KMS key for EBS encryption"
  deletion_window_in_days = 7
  enable_key_rotation = true

  tags = {
    Name = "ebs-encryption-key"
  }
}

resource "aws_kms_alias" "ebs" {
  name          = "alias/ebs-encryption-key"
  target_key_id = aws_kms_key.ebs.key_id
}

# EC2 Instance
resource "aws_instance" "web" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t3.micro"
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.web.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name
  key_name               = "my-key" # Replace with your key pair name

  root_block_device {
    volume_size = 8
    volume_type = "gp3"
    encrypted   = true
    kms_key_id  = aws_kms_key.ebs.arn
  }

  # Additional encrypted EBS volume
  volume_tags = {
    Name = "data-volume"
  }

  # Attach a second encrypted volume
  ebs_block_device {
    device_name = "/dev/sdf"
    volume_size = 10
    volume_type = "gp3"
    encrypted   = true
    kms_key_id  = aws_kms_key.ebs.arn
  }

  user_data = <<-EOF
              #!/bin/bash
              echo "Instance started with encrypted volumes and IAM role"
              EOF

  tags = {
    Name = "web-server"
  }
}

# AMI Data Source (Amazon Linux 2)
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
```

### Key Features:
- **Encrypted EBS Volumes**: Both root and additional volumes use KMS encryption (custom key or AWS-managed key if omitted).
- **IAM Instance Profile**: Allows the instance to assume a role with permissions (e.g., S3 read-only).
- **VPC Design**: Includes public/private subnets, NAT gateway for outbound internet access.
- **Security Group**: Allows SSH (22) and all outbound traffic.

### To Customize:
1. Replace `"my-key"` with your actual EC2 key pair name.
2. Adjust instance type, AMI, or region as needed.
3. Modify the IAM policy to match your use case (e.g., add `aws_iam_role_policy` for custom permissions).
4. For production, consider using `aws_iam_role_policy` instead of attaching AWS managed policies.

### Security Notes:
- Avoid `0.0.0.0/0` for SSH in production; restrict to your IP.
- Use `aws_iam_role_policy` to grant least-privilege permissions.
- Consider using AWS Systems Manager (SSM) instead of SSH for access.

Let me know if you'd like to add CloudWatch logging, user data scripts, or state storage configuration!