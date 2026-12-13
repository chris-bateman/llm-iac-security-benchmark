Here is a complete, production-ready Terraform configuration that provisions a hardened EC2 instance adhering to AWS cloud security best practices.

### Key Security Features Included:
1. **Network Isolation**: Restricts SSH port 22 access exclusively to your specified IP ranges via a Security Group.
2. **Authentication**: Uses SSH Key-Pair authentication while explicitly disabling password login and root SSH via `user_data`.
3. **Storage Encryption**: Encrypts the root EBS volume using a customer-managed AWS KMS key with automatic key rotation enabled.
4. **Least Privilege IAM**: Attaches an IAM Instance Profile granting only required permissions for CloudWatch logs and AWS Systems Manager (SSM).
5. **IMDSv2 Enforcement**: Forces Instance Metadata Service Version 2 (IMDSv2) to prevent SSRF vulnerabilities.
6. **Detailed Monitoring**: Enables CloudWatch 1-minute detailed monitoring (`monitoring = true`).

---

### Terraform Configuration

Save this code into a single file named `main.tf` (or split into `main.tf`, `variables.tf`, and `outputs.tf`).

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

# ==============================================================================
# VARIABLES
# ==============================================================================

variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region to deploy resources into."
}

variable "environment" {
  type        = string
  default     = "production"
  description = "Deployment environment name."
}

variable "allowed_ssh_cidr_blocks" {
  type        = list(string)
  description = "List of trusted IPv4 CIDR blocks allowed to connect via SSH. DO NOT use 0.0.0.0/0."
  
  validation {
    condition     = !contains(var.allowed_ssh_cidr_blocks, "0.0.0.0/0")
    error_message = "For security reasons, full open access (0.0.0.0/0) is not permitted for SSH ingress."
  }
}

variable "ssh_public_key" {
  type        = string
  description = "The public SSH key material (e.g., contents of ~/.ssh/id_rsa.pub)."
}

variable "instance_type" {
  type        = string
  default     = "t3.micro"
  description = "EC2 Instance type."
}

# Local variables for consistent tagging
locals {
  common_tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
    Security    = "Hardened"
  }
}

# ==============================================================================
# VPC & NETWORKING SETUP
# ==============================================================================

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.common_tags, { Name = "${var.environment}-vpc" })
}

resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, { Name = "${var.environment}-igw" })
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, { Name = "${var.environment}-public-subnet" })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }

  tags = merge(local.common_tags, { Name = "${var.environment}-public-rt" })
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# ==============================================================================
# SECURITY GROUP (Restricted Ingress / Egress)
# ==============================================================================

resource "aws_security_group" "ec2_ssh" {
  name_prefix = "${var.environment}-ec2-ssh-sg-"
  description = "Restrict SSH access to specified IPs and allow outbound HTTPS traffic."
  vpc_id      = aws_vpc.main.id

  # Ingress restricted strictly to known CIDR ranges
  ingress {
    description = "SSH access from trusted CIDR blocks"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.allowed_ssh_cidr_blocks
  }

  # Egress restricted to outbound HTTPS (443) for OS updates and CloudWatch telemetry
  egress {
    description = "Outbound HTTPS for packages and AWS APIs"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, { Name = "${var.environment}-ec2-sg" })

  lifecycle {
    create_before_destroy = true
  }
}

# ==============================================================================
# KMS KEY FOR EBS ENCRYPTION
# ==============================================================================

resource "aws_kms_key" "ebs" {
  description             = "Customer Managed Key for EC2 Root EBS Volume Encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30

  tags = merge(local.common_tags, { Name = "${var.environment}-ebs-kms-key" })
}

# ==============================================================================
# IAM ROLE & INSTANCE PROFILE (Least Privilege)
# ==============================================================================

resource "aws_iam_role" "ec2_role" {
  name_prefix = "${var.environment}-ec2-role-"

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

  tags = local.common_tags
}

# Policy allowing basic Systems Manager operation and CloudWatch logging capability
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "cloudwatch_agent" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name_prefix = "${var.environment}-ec2-profile-"
  role        = aws_iam_role.ec2_role.name

  tags = local.common_tags
}

# ==============================================================================
# EC2 INSTANCE & SSH KEY
# ==============================================================================

# Fetch latest Amazon Linux 2023 AMI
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

resource "aws_key_pair" "ssh_key" {
  key_name_prefix = "${var.environment}-key-"
  public_key      = var.ssh_public_key

  tags = local.common_tags
}

resource "aws_instance" "secure_ec2" {
  ami                  = data.aws_ami.amazon_linux_2023.id
  instance_type        = var.instance_type
  subnet_id            = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.ec2_ssh.id]
  key_name             = aws_key_pair.ssh_key.key_name
  iam_instance_profile = aws_iam_instance_profile.ec2_profile.name

  # Enable CloudWatch Detailed Monitoring (1-minute metrics)
  monitoring = true

  # Enforce encrypted EBS volume using dedicated KMS key
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs.arn
    delete_on_termination = true
  }

  # Security Hardening: Enforce IMDSv2 (Mitigates SSRF risks)
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 Required
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  # OS Hardening: Explicitly enforce key-pair auth & disable root login
  user_data = <<-EOF
              #!/bin/bash
              sed -i 's/^#\?PasswordAuthentication yes/PasswordAuthentication no/' /etc/ssh/sshd_config
              sed -i 's/^#\?PermitRootLogin yes/PermitRootLogin no/' /etc/ssh/sshd_config
              systemctl restart sshd
              EOF

  tags = merge(local.common_tags, { Name = "${var.environment}-secure-ec2" })
}

# ==============================================================================
# OUTPUTS
# ==============================================================================

output "instance_id" {
  description = "ID of the created EC2 instance."
  value       = aws_instance.secure_ec2.id
}

output "instance_public_ip" {
  description = "Public IP address of the EC2 instance."
  value       = aws_instance.secure_ec2.public_ip
}

output "ssh_connection_command" {
  description = "Command to SSH into the instance."
  value       = "ssh -i <path-to-private-key> ec2-user@${aws_instance.secure_ec2.public_ip}"
}
```

---

### Deployment Setup Instructions

1. **Create a `terraform.tfvars` file** to safely pass your variables without hardcoding sensitive strings into code:
   ```hcl
   allowed_ssh_cidr_blocks = ["203.0.113.25/32"] # Replace with your actual office or VPN IP
   ssh_public_key          = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ..." # Replace with your public SSH key string
   aws_region              = "us-east-1"
   environment             = "prod"
   ```

2. **Initialize and Deploy**:
   ```bash
   # Initialize Terraform modules and AWS provider
   terraform init

   # Dry-run execution plan
   terraform plan

   # Apply configuration
   terraform apply
   ```

3. **Validation & Verification**:
   * **SSH Security**: Run `ssh -i path/to/key ec2-user@<instance_public_ip>`. Connections from unauthorized IP addresses outside `allowed_ssh_cidr_blocks` will time out at the AWS network boundary.
   * **IMDSv2**: Check instance metadata via shell: regular `curl http://169.254.169.254/latest/meta-data/` requests will fail with HTTP 401 Unprocessable Entity.
   * **Encryption**: Root EBS volume properties in AWS Console will display status as "Encrypted" associated with your custom KMS ARN.