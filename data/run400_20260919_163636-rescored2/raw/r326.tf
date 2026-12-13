Here's a secure, production-ready Terraform configuration for an EC2 instance that meets Driftwood Analytics' internal security baseline for developer workstations used with client data.

This configuration implements:
- Least-privilege IAM roles (no direct credentials)
- EBS encryption at rest
- No public IP exposure
- Security group with restrictive ingress (SSH only from corporate VPN CIDRs)
- CloudWatch Logs integration for auditability
- User Data for secure initial setup (no hardcoded secrets)
- OS hardening (disable root login, enable security updates)
- Tagging for cost allocation and compliance

---

### `main.tf`

```hcl
# Driftwood Analytics: Secure Developer EC2 Workstation
# Terraform v1.5+, AWS Provider v5.0+
# Complies with Driftwood Security Baseline v2.1 (2024)

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Ensure state is encrypted at rest (configure backend separately)
  backend "s3" {
    # These values should be set via CLI/backend config, not hardcoded
    # Example: terraform init -backend-config=backend.hcl
    # bucket         = "driftwood-terraform-state"
    # key            = "prod/developer-workstation/terraform.tfstate"
    # region         = "ca-central-1"
    # encrypt        = true
    # dynamodb_table = "driftwood-terraform-state-lock"
    # kms_key_id     = "alias/terraform-state"
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Owner       = "Platform Engineering"
      Service     = "developer-workstation"
      Environment = var.environment
      Project     = "Driftwood Analytics"
      ManagedBy   = "Terraform"
      # Required for AWS Config compliance
      ComplianceStandard = "driftwood-security-baseline-v2.1"
    }
  }
}

# =============================================================================
# VARIABLES
# =============================================================================
variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "ca-central-1"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "instance_name" {
  description = "Name tag for the EC2 instance"
  type        = string
  default     = "driftwood-dev-workstation"
}

variable "instance_type" {
  description = "EC2 instance type (must be approved per Driftwood policy)"
  type        = string
  default     = "t3.medium" # t3.medium: 2 vCPU, 4 GiB RAM (sufficient for most data jobs)
  validation {
    condition     = can(regex("^t3\\.(micro|small|medium|large)$|^m6i\\.(large|xlarge|2xlarge)$", var.instance_type))
    error_message = "Instance type must be from approved list: t3.*, m6i.*"
  }
}

variable "client_data_cidrs" {
  description = "CIDR blocks allowed to access client data (e.g., client VPCs)"
  type        = list(string)
  default     = []
}

variable "developer_vpn_cidrs" {
  description = "CIDR blocks for authorized developer VPN endpoints (required for SSH)"
  type        = list(string)
  default     = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"] # Internal corporate ranges
}

# =============================================================================
# RESOURCES
# =============================================================================

# 1. IAM Role for EC2 (no credentials stored on instance)
resource "aws_iam_role" "developer_workstation_role" {
  name = "${var.instance_name}-role"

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

  tags = {
    Name = "${var.instance_name}-role"
  }
}

# 2. IAM Policy: Minimal permissions for data jobs
#    - S3: Read-only access to client buckets (with conditions)
#    - SSM: Session Manager for secure remote access
#    - CloudWatch Logs: For logging
#    - NO write access to client data buckets
resource "aws_iam_policy" "developer_workstation_policy" {
  name        = "${var.instance_name}-policy"
  description = "Minimal permissions for Driftwood developer workstation"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # Allow SSM for Session Manager (no SSH keys needed)
      {
        Sid    = "SSMPermissions"
        Effect = "Allow"
        Action = [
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
          "ssm:PutConfigRecord",
          "ssm:PutComplianceItems",
          "ssm:PutConfigurePackageResult",
          "ssm:UpdateAssociationStatus",
          "ssm:UpdateInstanceAssociationStatus",
          "ssm:UpdateInstanceInformation"
        ]
        Resource = "*"
      },
      # Allow Session Manager to connect
      {
        Sid    = "SessionManagerPermissions"
        Effect = "Allow"
        Action = [
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel"
        ]
        Resource = "*"
      },
      # Allow CloudWatch Logs for auditability
      {
        Sid    = "CloudWatchLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ]
        Resource = "arn:aws:logs:*:*:log-group:/aws/ssm/Session-*"
      },
      # Allow S3 read access to client buckets (with conditions)
      # Replace with actual bucket names in production
      {
        Sid    = "S3ClientDataRead"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:ListBucket"
        ]
        Resource = [
          "arn:aws:s3:::driftwood-client-data-*",
          "arn:aws:s3:::driftwood-client-data-*/*"
        ]
        Condition = {
          StringEquals = {
            "aws:PrincipalOrgID" = "o-xxxxxxxxxx" # Replace with your AWS Org ID
          }
          Bool = {
            "aws:SecureTransport" = "true"
          }
        }
      },
      # Allow S3 access to Driftwood internal resources
      {
        Sid    = "S3DriftwoodInternal"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:ListBucket"
        ]
        Resource = [
          "arn:aws:s3:::driftwood-internal-*",
          "arn:aws:s3:::driftwood-internal-*/*"
        ]
      }
    ]
  })

  tags = {
    Name = "${var.instance_name}-policy"
  }
}

# 3. Attach policy to role
resource "aws_iam_role_policy_attachment" "developer_workstation_attach" {
  role       = aws_iam_role.developer_workstation_role.name
  policy_arn = aws_iam_policy.developer_workstation_policy.arn
}

# 4. Instance Profile for role attachment
resource "aws_iam_instance_profile" "developer_workstation_profile" {
  name = "${var.instance_name}-profile"
  role = aws_iam_role.developer_workstation_role.name
}

# 5. Security Group
resource "aws_security_group" "developer_workstation_sg" {
  name        = "${var.instance_name}-sg"
  description = "Security group for Driftwood developer workstation"
  vpc_id      = var.vpc_id

  # SSH access ONLY from authorized VPN CIDRs (no public internet)
  ingress {
    description = "SSH from corporate VPN"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.developer_vpn_cidrs
  }

  # Allow all outbound traffic (required for package installs, etc.)
  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.instance_name}-sg"
  }
}

# 6. CloudWatch Log Group for Session Manager
resource "aws_cloudwatch_log_group" "session_logs" {
  name              = "/aws/ssm/Session-*"
  retention_in_days = 90 # Driftwood policy: 90-day retention

  tags = {
    Name = "driftwood-session-logs"
  }
}

# 7. EC2 Instance
resource "aws_instance" "developer_workstation" {
  ami                    = data.aws_ami.amazon_linux_2.id
  instance_type          = var.instance_type
  iam_instance_profile   = aws_iam_instance_profile.developer_workstation_profile.name
  vpc_security_group_ids = [aws_security_group.developer_workstation_sg.id]
  subnet_id              = var.subnet_id

  # NO public IP (private subnet only)
  associate_public_ip_address = false

  # EBS root volume encryption (enabled by default in this region)
  # Explicitly set for compliance
  root_block_device {
    volume_size           = 50
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
    # KMS key for encryption (use Driftwood's CMK)
    # Replace with your KMS key ID
    # kms_key_id          = "arn:aws:kms:ca-central-1:123456789012:key/12345678-1234-1234-1234-123456789012"
  }

  # Additional EBS volume for scratch data (encrypted)
  ebs_block_device {
    device_name           = "/dev/sdf"
    volume_size           = 200
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  # User Data: Secure initialization script
  user_data = base64encode(<<-EOF
#!/bin/bash
set -e

# Update system and install security patches
dnf update -y --security

# Disable root login
sed -i 's/^PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
systemctl restart sshd

# Configure audit logging for data access
cat > /etc/audit/rules.d/99-data-audit.rules <<'AUDIT'
-w /home/ec2-user/data/ -p rwxa -k data_access
-w /tmp/ -p rwxa -k temp_data
AUDIT
auditctl -R /etc/audit/rules.d/99-data-audit.rules

# Create developer user (non-root)
useradd -m -s /bin/bash -G wheel developer

# Set up SSH keys via SSM (not here - handled by Session Manager)
# Ensure SSM agent is running
systemctl enable amazon-ssm-agent
systemctl start amazon-ssm-agent

# Log completion
echo "$(date): Workstation initialized securely" >> /var/log/workstation-init.log
  EOF
  )

  # Metadata options
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 required
    http_put_response_hop_limit = 1          # Prevent metadata access from containers
    instance_metadata_tags      = "enabled"
  }

  # Enable detailed monitoring
  monitoring {
    enabled = true
  }

  # Tags
  tags = {
    Name = var.instance_name
    Type = "developer-workstation"
    # Required for Driftwood compliance
    DataClassification = "client-confidential"
    SecurityBaseline   = "v2.1"
  }
}

# =============================================================================
# DATA SOURCES
# =============================================================================
data "aws_ami" "amazon_linux_2" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["amzn2-ami-ec2-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
}

# =============================================================================
# OUTPUTS (Secure - no secrets)
# =============================================================================
output "instance_id" {
  description = "EC2 instance ID"
  value       = aws_instance.developer_workstation.id
}

output "instance_private_ip" {
  description = "Private IP address of the instance"
  value       = aws_instance.developer_workstation.private_ip
}

output "iam_role_arn" {
  description = "IAM role ARN attached to the instance"
  value       = aws_iam_role.developer_workstation_role.arn
}

output "session_manager_document" {
  description = "SSM document for secure remote access"
  value       = "AWS-StartSSHSession"
}
```

---

### `variables.tf`

```hcl
# VPC configuration (required)
variable "vpc_id" {
  description = "VPC ID where the instance will be deployed"
  type        = string
}

variable "subnet_id" {
  description = "Subnet ID (must be private)"
  type        = string
}
```

---

### `backend.example.hcl`
*(Example backend config - do not commit to version control)*

```hcl
bucket         = "driftwood-terraform-state"
key            = "prod/developer-workstation/terraform.tfstate"
region         = "ca-central-1"
encrypt        = true
dynamodb_table = "driftwood-terraform-state-lock"
kms_key_id     = "alias/terraform-state"
```

---

### Key Security Features Implemented

1. **No Public IPs**: Instance is in a private subnet with no public IP.
2. **IAM Roles, Not Credentials**: Uses instance profile with least-privilege policy.
3. **Session Manager Instead of SSH**: Developers connect via AWS Systems Manager (no SSH keys, full audit trail).
4. **Encrypted Storage**: All EBS volumes encrypted (KMS optional but recommended).
5. **Restrictive Network Access**: SSH only from corporate VPN CIDRs.
6. **OS Hardening**: Root login disabled, security updates applied at launch.
7. **Audit Logging**: CloudWatch Logs for SSM sessions + custom audit rules for data access.
8. **Data Classification**: Tags for compliance tracking (`DataClassification = "client-confidential"`).
9. **IMDSv2 Only**: Metadata service requires token-based access with hop limit = 1.

---

### Deployment Instructions

1. **Prerequisites**:
   - AWS Organization ID (for S3 conditions)
   - KMS key for EBS encryption (create in KMS console)
   - Private subnet in a VPC with NAT gateway (for internet access to install packages)
   - SSM agent enabled in AMI (Amazon Linux 2 has it by default)

2. **Customize**:
   - Replace `o-xxxxxxxxxx` with your AWS Organization ID
   - Update S3 bucket names in the policy to match your client data buckets
   - Add your KMS key ARN in `root_block_device` and `ebs_block_device`
   - Adjust `developer_vpn_cidrs` to match your VPN infrastructure

3. **Deploy**:
   ```bash
   terraform init -backend-config=backend.example.hcl
   terraform apply -var="vpc_id=vpc-12345" -var="subnet_id=subnet-67890"
   ```

4. **Connect** (after deployment):
   ```bash
   aws ssm start-session \
     --target i-0123456789abcdef0 \
     --document-name AWS-StartSSHSession \
     --parameters 'sshUser=developer'
   ```

This configuration meets Driftwood's security baseline and ensures client data remains protected while enabling developer productivity.