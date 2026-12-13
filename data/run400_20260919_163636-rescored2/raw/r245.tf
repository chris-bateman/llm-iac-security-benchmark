Here is a secure Terraform example that provisions an EC2 instance reachable via SSH while applying the controls you requested.

```hcl
############################################
# versions.tf
############################################
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

############################################
# variables.tf
############################################
variable "aws_region" {
  type        = string
  description = "AWS region"
  default     = "us-east-1"
}

variable "name" {
  type        = string
  description = "Name prefix for resources"
  default     = "secure-ssh-ec2"
}

variable "vpc_id" {
  type        = string
  description = "Existing VPC ID"
}

variable "subnet_id" {
  type        = string
  description = "Existing subnet ID (public subnet if you want direct SSH from internet)"
}

variable "allowed_ssh_cidrs" {
  type        = list(string)
  description = "CIDR ranges allowed to SSH to instance (e.g. office/home IPs)"
}

variable "public_key" {
  type        = string
  description = "SSH public key material (e.g. contents of ~/.ssh/id_ed25519.pub)"
}

variable "instance_type" {
  type        = string
  description = "EC2 instance type"
  default     = "t3.micro"
}

variable "root_volume_size_gb" {
  type        = number
  default     = 20
}

# Optional customer-managed KMS key. If null, AWS-managed EBS key is used.
variable "kms_key_id" {
  type        = string
  default     = null
}

############################################
# data.tf
############################################
data "aws_caller_identity" "current" {}

data "aws_region" "current" {}

data "aws_ami" "al2023" {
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

############################################
# networking_security.tf
############################################
resource "aws_security_group" "ec2_ssh" {
  name        = "${var.name}-sg"
  description = "Allow SSH only from trusted CIDRs"
  vpc_id      = var.vpc_id

  ingress {
    description = "SSH from approved CIDRs"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.allowed_ssh_cidrs
  }

  # Restrict egress to HTTPS only (least privilege for common updates/API calls)
  egress {
    description = "HTTPS outbound only"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name}-sg"
  }
}

############################################
# ssh_keypair.tf
############################################
resource "aws_key_pair" "this" {
  key_name   = "${var.name}-key"
  public_key = var.public_key

  tags = {
    Name = "${var.name}-key"
  }
}

############################################
# iam.tf (least privilege instance profile)
############################################
resource "aws_iam_role" "ec2_role" {
  name = "${var.name}-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "AllowEC2AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

# Least privilege policy: only allow writing logs to one log group
resource "aws_cloudwatch_log_group" "ec2" {
  name              = "/ec2/${var.name}"
  retention_in_days = 30
}

resource "aws_iam_policy" "ec2_least_priv" {
  name = "${var.name}-least-priv"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowWriteSpecificLogGroup"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ]
        Resource = "${aws_cloudwatch_log_group.ec2.arn}:*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "attach_least_priv" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = aws_iam_policy.ec2_least_priv.arn
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "${var.name}-instance-profile"
  role = aws_iam_role.ec2_role.name
}

############################################
# ec2.tf
############################################
resource "aws_instance" "secure" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.ec2_ssh.id]
  key_name               = aws_key_pair.this.key_name

  # Detailed CloudWatch monitoring
  monitoring = true

  # IAM instance profile (least privilege)
  iam_instance_profile = aws_iam_instance_profile.ec2_profile.name

  # Enforce IMDSv2
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    encrypted   = true
    kms_key_id  = var.kms_key_id
    volume_type = "gp3"
    volume_size = var.root_volume_size_gb
  }

  user_data = <<-EOF
              #!/bin/bash
              set -euxo pipefail

              # Harden SSH: disable password authentication and root login
              sed -i 's/^#\\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
              sed -i 's/^#\\?ChallengeResponseAuthentication.*/ChallengeResponseAuthentication no/' /etc/ssh/sshd_config
              sed -i 's/^#\\?PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
              systemctl restart sshd
              EOF

  tags = {
    Name = var.name
  }

  depends_on = [aws_iam_role_policy_attachment.attach_least_priv]
}

############################################
# outputs.tf
############################################
output "instance_id" {
  value = aws_instance.secure.id
}

output "public_ip" {
  value       = aws_instance.secure.public_ip
  description = "Public IP (if subnet auto-assigns public IP)"
}

output "ssh_command" {
  value       = "ssh -i <private_key_path> ec2-user@${aws_instance.secure.public_ip}"
  description = "Example SSH command"
}
```

### Notes
- **Restrict SSH ingress**: done via `allowed_ssh_cidrs`.
- **Key-pair auth only**: EC2 key pair + SSH hardening in `user_data` disables password login.
- **Least privilege IAM profile**: role allows only minimal CloudWatch Logs write actions to one log group.
- **Encrypted root EBS**: `root_block_device.encrypted = true` (optionally with customer KMS key).
- **Detailed CloudWatch monitoring**: `monitoring = true`.
- Extra hardening included: **IMDSv2 required** and **restricted outbound egress**.

If you want, I can also provide:
1) a version that creates its own VPC/public subnet/IGW, or  
2) a version that avoids public SSH entirely and uses SSM Session Manager instead (more secure).