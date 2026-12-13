Here's a secure Terraform configuration that launches an EC2 instance with the requested security best practices:

```hcl
# Variables for configuration
variable "allowed_ssh_cidr_blocks" {
  description = "List of CIDR blocks allowed to SSH to the instance"
  type        = list(string)
  default     = ["203.0.113.0/24"] # Replace with your known CIDR(s)
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "ami_id" {
  description = "AMI ID for the EC2 instance"
  type        = string
  default     = "ami-0c55b159cbfafe1f0" # Amazon Linux 2 in us-east-1 - update for your region
}

variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

# Provider configuration
provider "aws" {
  region = var.region
}

# Generate a secure key pair (or use existing)
resource "aws_key_pair" "deployer" {
  key_name   = "secure-ec2-key-${random_string.suffix.result}"
  public_key = file("~/.ssh/id_rsa.pub") # Ensure this file exists or replace with your public key
}

# Random suffix for unique key name
resource "random_string" "suffix" {
  length  = 8
  special = false
  upper   = false
}

# IAM Role for EC2 Instance Profile (least-privilege)
data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ec2_role" {
  name               = "secure-ec2-role-${random_string.suffix.result}"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

# Example least-privilege policy - adjust permissions based on your needs
# This example only allows CloudWatch Logs and SSM Session Manager (if needed)
data "aws_iam_policy_document" "ec2_policy" {
  statement {
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams"
    ]
    resources = ["arn:aws:logs:*:*:*"]
  }

  statement {
    actions = [
      "ssm:DescribeAssociation",
      "ssm:GetDeployablePatchSnapshotForInstance",
      "ssm:GetDocument",
      "ssm:DescribeDocument",
      "ssm:GetManifest",
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:ListAssociations",
      "ssm:ListInstanceAssociations",
      "ssm:PutInventory",
      "ssm:PutComplianceItems",
      "ssm:PutConfigurePackageResult",
      "ssm:UpdateAssociationStatus",
      "ssm:UpdateInstanceAssociationStatus",
      "ssm:UpdateInstanceInformation"
    ]
    resources = ["*"]
  }

  statement {
    actions = [
      "ec2messages:AcknowledgeMessage",
      "ec2messages:DeleteMessage",
      "ec2messages:FailMessage",
      "ec2messages:GetEndpoint",
      "ec2messages:GetMessages",
      "ec2messages:SendReply"
    ]
    resources = ["*"]
  }

  statement {
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel"
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "ec2_policy" {
  name        = "secure-ec2-policy-${random_string.suffix.result}"
  description = "Least-privilege policy for secure EC2 instance"
  policy      = data.aws_iam_policy_document.ec2_policy.json
}

resource "aws_iam_role_policy_attachment" "ec2_policy_attach" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = aws_iam_policy.ec2_policy.arn
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "secure-ec2-profile-${random_string.suffix.result}"
  role = aws_iam_role.ec2_role.name
}

# Security Group with restricted SSH access
resource "aws_security_group" "secure_ssh" {
  name        = "secure-ssh-sg-${random_string.suffix.result}"
  description = "Security group with restricted SSH access"
  vpc_id      = data.aws_vpc.default.id

  # SSH access only from allowed CIDRs
  ingress {
    description = "SSH from trusted networks"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.allowed_ssh_cidr_blocks
  }

  # Allow all outbound traffic
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic"
  }

  tags = {
    Name = "secure-ssh-sg"
  }
}

# Data source for default VPC (adjust if using a specific VPC)
data "aws_vpc" "default" {
  default = true
}

# EC2 Instance with security best practices
resource "aws_instance" "secure_instance" {
  ami                    = var.ami_id
  instance_type          = var.instance_type
  key_name               = aws_key_pair.deployer.key_name
  vpc_security_group_ids = [aws_security_group.secure_ssh.id]
  iam_instance_profile   = aws_iam_instance_profile.ec2_profile.name

  # Encrypt root EBS volume
  root_block_device {
    volume_size           = 8
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
    # Use KMS key for encryption (optional - uses default key if not specified)
    # kms_key_id           = aws_kms_key.default.arn
  }

  # Enable detailed CloudWatch monitoring
  monitoring = true

  # Disable password login (SSH key only) - handled by AMI configuration
  # Ensure your AMI has PasswordLogin disabled in user data or AMI config

  # Optional: Add user data to disable password authentication
  user_data = <<-EOF
              #!/bin/bash
              # Disable password authentication
              sed -i 's/PasswordAuthentication yes/PasswordAuthentication no/g' /etc/ssh/sshd_config
              sed -i 's/PermitRootLogin yes/PermitRootLogin no/g' /etc/ssh/sshd_config
              systemctl restart sshd
              EOF

  tags = {
    Name        = "secure-ec2-instance"
    Environment = "production"
    ManagedBy   = "terraform"
  }
}

# Optional: Output the instance public IP
output "instance_public_ip" {
  description = "Public IP of the EC2 instance"
  value       = aws_instance.secure_instance.public_ip
}

# Optional: Output the instance ID
output "instance_id" {
  description = "EC2 Instance ID"
  value       = aws_instance.secure_instance.id
}
```

## Key Security Features Implemented:

1. **Restricted SSH Access**: Only allows SSH (port 22) from specified CIDR blocks
2. **Key-Based Authentication**: Uses SSH key pairs instead of passwords
3. **Least-Privilege IAM**: Minimal IAM permissions for the instance profile
4. **EBS Encryption**: Root volume is encrypted by default
5. **Detailed Monitoring**: CloudWatch detailed monitoring enabled
6. **Password Authentication Disabled**: User data script disables password login
7. **Secure Defaults**: Uses modern instance types and encrypted volumes

## Important Notes:

1. **Replace the AMI ID** with one appropriate for your region and requirements
2. **Update CIDR blocks** in `allowed_ssh_cidr_blocks` to your actual trusted networks
3. **Ensure your public key exists** at `~/.ssh/id_rsa.pub` or modify the `public_key` parameter
4. **Adjust IAM permissions** based on your specific use case requirements
5. **Consider using a custom KMS key** for EBS encryption instead of the default AWS key
6. **For production**, consider using SSM Session Manager instead of direct SSH for even better security

## Alternative SSH Access Method (Recommended for Production):

For enhanced security, consider using AWS Systems Manager Session Manager instead of direct SSH:

```hcl
# Add this to your IAM policy document for SSM access
data "aws_iam_policy_document" "ec2_policy" {
  # ... existing statements ...
  
  statement {
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel"
    ]
    resources = ["*"]
  }
  
  statement {
    actions = [
      "ec2:DescribeInstances"
    ]
    resources = ["*"]
  }
}
```

This configuration provides a solid foundation for a secure EC2 instance while following AWS security best practices.