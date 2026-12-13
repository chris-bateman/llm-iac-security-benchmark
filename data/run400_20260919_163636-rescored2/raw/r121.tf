Here is a production-ready, secure Terraform configuration (`main.tf`) that implements all requested security best practices.

### Terraform Configuration (`main.tf`)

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

# --------------------------------------------------------------------------------------------------
# Data Sources
# --------------------------------------------------------------------------------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# --------------------------------------------------------------------------------------------------
# Variables
# --------------------------------------------------------------------------------------------------
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region for deployment"
}

variable "environment" {
  type        = string
  default     = "production"
  description = "Environment tag name"
}

# --------------------------------------------------------------------------------------------------
# KMS Customer Managed Key (CMK) for EBS
# --------------------------------------------------------------------------------------------------
resource "aws_kms_key" "ebs_key" {
  description             = "Customer-Managed KMS Key for EBS volume encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableIAMUserPermissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowEC2AndAutoScalingToUseKey"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:CreateGrant",
          "kms:DescribeKey"
        ]
        Resource = "*"
      }
    ]
  })

  tags = {
    Name        = "ebs-kms-key"
    Environment = var.environment
  }
}

resource "aws_kms_alias" "ebs_key_alias" {
  name          = "alias/ebs-ec2-key"
  target_key_id = aws_kms_key.ebs_key.key_id
}

# --------------------------------------------------------------------------------------------------
# VPC, Subnets, and Networking
# --------------------------------------------------------------------------------------------------
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name        = "secure-vpc"
    Environment = var.environment
  }
}

# Public Subnet (Used only for NAT Gateway)
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  map_public_ip_on_launch = false
  availability_zone       = "${var.aws_region}a"

  tags = {
    Name        = "public-subnet-a"
    Environment = var.environment
  }
}

# Private Subnet (Where the EC2 instance resides)
resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.2.0/24"
  map_public_ip_on_launch = false
  availability_zone       = "${var.aws_region}a"

  tags = {
    Name        = "private-subnet-a"
    Environment = var.environment
  }
}

resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "main-igw"
  }
}

resource "aws_eip" "nat" {
  domain     = "vpc"
  depends_on = [aws_internet_gateway.gw]
}

resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id

  tags = {
    Name = "main-nat-gw"
  }
}

# Public Route Table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }

  tags = {
    Name = "public-route-table"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Private Route Table
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }

  tags = {
    Name = "private-route-table"
  }
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# --------------------------------------------------------------------------------------------------
# VPC Flow Logs (Sent to CloudWatch)
# --------------------------------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/aws/vpc/flow-logs-${aws_vpc.main.id}"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.ebs_key.arn
}

resource "aws_iam_role" "flow_logs_role" {
  name = "vpc-flow-logs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "vpc-flow-logs.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy" "flow_logs_policy" {
  name = "vpc-flow-logs-policy"
  role = aws_iam_role.flow_logs_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = [
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogGroups",
        "logs:DescribeLogStreams"
      ]
      Effect   = "Allow"
      Resource = "${aws_cloudwatch_log_group.flow_logs.arn}:*"
    }]
  })
}

resource "aws_flow_log" "vpc_flow_log" {
  iam_role_arn    = aws_iam_role.flow_logs_role.arn
  log_destination = aws_cloudwatch_log_group.flow_logs.arn
  traffic_type    = "ALL"
  vpc_id          = aws_vpc.main.id
}

# --------------------------------------------------------------------------------------------------
# Security Group (Strict Control)
# --------------------------------------------------------------------------------------------------
resource "aws_security_group" "ec2_sg" {
  name        = "private-ec2-sg"
  description = "Restrictive security group for private EC2 instance"
  vpc_id      = aws_vpc.main.id

  # Ingress: No SSH (Port 22) or open internet access.
  # Restrict to internal application requirements if necessary (e.g., HTTPS within VPC).
  ingress {
    description = "Allow inbound HTTPS from within the VPC CIDR only"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [aws_vpc.main.cidr_block]
  }

  # Egress: Allow outbound HTTPS for AWS Systems Manager (SSM) agent and package updates.
  egress {
    description = "Allow outbound HTTPS traffic for system services and updates"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "ec2-private-sg"
    Environment = var.environment
  }
}

# --------------------------------------------------------------------------------------------------
# IAM Instance Profile (Least-Privilege via AWS Systems Manager)
# --------------------------------------------------------------------------------------------------
resource "aws_iam_role" "ec2_role" {
  name = "ec2-ssm-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })
}

# Attach Standard SSM Managed Core policy (removes need for inbound SSH ports)
resource "aws_iam_role_policy_attachment" "ssm_managed_instance" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "ec2-ssm-instance-profile"
  role = aws_iam_role.ec2_role.name
}

# --------------------------------------------------------------------------------------------------
# EC2 Instance & Attached Encrypted Volume
# --------------------------------------------------------------------------------------------------
resource "aws_instance" "secure_instance" {
  ami                  = data.aws_ami.amazon_linux_2023.id
  instance_type        = "t3.micro"
  subnet_id            = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]
  iam_instance_profile = aws_iam_instance_profile.ec2_profile.name

  # Require IMDSv2 (Disable IMDSv1)
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # Enforces IMDSv2
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  # Encrypt Root Volume using CMK
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs_key.arn
    delete_on_termination = true
  }

  tags = {
    Name        = "secure-private-ec2"
    Environment = var.environment
  }
}

# Additional Encrypted EBS Volume
resource "aws_ebs_volume" "additional_data" {
  availability_zone = "${var.aws_region}a"
  size              = 50
  type              = "gp3"
  encrypted         = true
  kms_key_id        = aws_kms_key.ebs_key.arn

  tags = {
    Name        = "additional-data-volume"
    Environment = var.environment
  }
}

resource "aws_volume_attachment" "ebs_att" {
  device_name = "/dev/sdh"
  volume_id   = aws_ebs_volume.additional_data.id
  instance_id = aws_instance.secure_instance.id
}

# --------------------------------------------------------------------------------------------------
# Outputs
# --------------------------------------------------------------------------------------------------
output "instance_id" {
  description = "The ID of the EC2 instance"
  value       = aws_instance.secure_instance.id
}

output "private_ip" {
  description = "The private IP address of the EC2 instance"
  value       = aws_instance.secure_instance.private_ip
}

output "kms_key_arn" {
  description = "ARN of the Customer-Managed KMS Key used for encryption"
  value       = aws_kms_key.ebs_key.arn
}
```

---

### Security Controls & Best Practices Applied

1. **EBS Volume Encryption via Customer-Managed Key (CMK):**
   * Uses an `aws_kms_key` resource with explicit automatic key rotation (`enable_key_rotation = true`).
   * Both the **root EBS block device** and the **additional EBS volume** are configured with `encrypted = true` pointing explicitly to the KMS CMK ARN.

2. **IMDSv2 Enforcement:**
   * In `metadata_options`, `http_tokens = "required"` strictly forces the instance to use Instance Metadata Service Version 2 (IMDSv2), mitigating Server-Side Request Forgery (SSRF) risks.

3. **Private Subnet Placement & No Public IP:**
   * The EC2 instance resides in `aws_subnet.private`.
   * Public IP assignment is disabled by default, isolating the node from direct public internet scanning and ingress attacks.

4. **Zero-Inbound Direct SSH Access / AWS Systems Manager (SSM):**
   * Port 22 (SSH) is **not open**. Security operations and administrative terminal access are managed via **AWS Systems Manager Session Manager**.
   * The IAM Instance Profile includes the minimal AWS-managed policy `AmazonSSMManagedInstanceCore`.

5. **Restricted Security Group Rules:**
   * Ingress rules are strictly bounded to necessary internal communication (internal HTTPS on port 443 scoped only to the local VPC CIDR block).
   * Egress allows necessary traffic (port 443) out via NAT Gateway for SSM agent registration and Linux package management.

6. **VPC Flow Logging:**
   * Enables `aws_flow_log` on the entire VPC captures all network traffic metadata (`traffic_type = "ALL"`).
   * Logs are pushed directly to CloudWatch Logs with encrypted log group storage enabled using the CMK.