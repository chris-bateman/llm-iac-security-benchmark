Here's a secure Terraform configuration that implements all the requested security best practices:

```hcl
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

# ============================================================================
# VARIABLES
# ============================================================================
variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name (e.g., prod, staging, dev)"
  type        = string
  default     = "prod"
}

variable "instance_name" {
  description = "Name tag for the EC2 instance"
  type        = string
  default     = "secure-ec2-instance"
}

# ============================================================================
# KMS KEY FOR EBS ENCRYPTION (Customer-Managed)
# ============================================================================
resource "aws_kms_key" "ebs_key" {
  description             = "Customer-managed KMS key for EBS volume encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_key_policy.json
}

resource "aws_kms_alias" "ebs_key_alias" {
  name          = "alias/${var.environment}-ebs-key"
  target_key_id = aws_kms_key.ebs_key.key_id
}

data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid       = "Enable IAM User Permissions"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "IAM"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }

  statement {
    sid       = "Allow CloudWatch Logs to use key for encryption"
    effect    = "Allow"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_caller_identity.current.region}.amazonaws.com"]
    }
  }

  statement {
    sid       = "Allow EC2 to use key for EBS encryption"
    effect    = "Allow"
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["ec2.${data.aws_caller_identity.current.region}.amazonaws.com"]
    }
  }
}

# ============================================================================
# VPC WITH BEST PRACTICES
# ============================================================================
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${var.environment}-vpc"
  }
}

resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "${var.region}a"
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.environment}-private-subnet"
    Type = "Private"
  }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.environment}-igw"
  }
}

# NAT Gateway (required for private subnet egress)
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "${var.environment}-nat-eip"
  }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = {
    Name = "${var.environment}-nat-gw"
  }

  depends_on = [aws_internet_gateway.main]
}

resource "aws_subnet" "public" {
  count                  = 1
  vpc_id                 = aws_vpc.main.id
  cidr_block             = "10.0.0.0/24"
  availability_zone      = "${var.region}a"
  map_public_ip_on_launch = true

  tags = {
    Name = "${var.environment}-public-subnet"
    Type = "Public"
  }
}

# Route tables
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${var.environment}-public-rt"
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = {
    Name = "${var.environment}-private-rt"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public[0].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# ============================================================================
# VPC FLOW LOGS
# ============================================================================
resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/aws/vpc/flow-logs/${var.environment}"
  retention_in_days = 30
  tags = {
    Name = "${var.environment}-flow-logs"
  }
}

resource "aws_iam_role" "flow_logs_role" {
  name = "${var.environment}-vpc-flow-logs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "vpc-flow-logs.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_policy" "flow_logs_policy" {
  name        = "${var.environment}-vpc-flow-logs-policy"
  description = "Policy for VPC Flow Logs to write to CloudWatch"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogGroups",
          "logs:DescribeLogStreams"
        ]
        Effect   = "Allow"
        Resource = "${aws_cloudwatch_log_group.flow_logs.arn}:*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "flow_logs" {
  role       = aws_iam_role.flow_logs_role.name
  policy_arn = aws_iam_policy.flow_logs_policy.arn
}

resource "aws_flow_log" "vpc_flow_logs" {
  traffic_type    = "ALL"
  vpc_id          = aws_vpc.main.id
  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.flow_logs.arn
  iam_role_arn    = aws_iam_role.flow_logs_role.arn
}

# ============================================================================
# SECURITY GROUPS (LEAST PRIVILEGE)
# ============================================================================
resource "aws_security_group" "instance_sg" {
  name        = "${var.environment}-instance-sg"
  description = "Security group for secure EC2 instance"
  vpc_id      = aws_vpc.main.id

  # SSH access only from bastion or specific trusted IPs (example: corporate network)
  # Replace with your actual trusted CIDR or remove if using Systems Manager
  ingress {
    description = "SSH from trusted networks"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"] # Allow only from within VPC (e.g., via Systems Manager)
    # For direct SSH: cidr_blocks = ["YOUR_TRUSTED_IP/32"]
  }

  # HTTPS for web traffic (if applicable)
  ingress {
    description = "HTTPS from internal"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"]
  }

  # All outbound traffic allowed (to internet via NAT)
  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.environment}-instance-sg"
  }
}

# ============================================================================
# IAM INSTANCE PROFILE (LEAST PRIVILEGE)
# ============================================================================
resource "aws_iam_role" "instance_role" {
  name = "${var.environment}-ec2-instance-role"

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

# Least-privilege policy: Only allow SSM and CloudWatch Logs (no S3, no EC2 actions)
resource "aws_iam_policy" "instance_policy" {
  name        = "${var.environment}-ec2-instance-policy"
  description = "Least-privilege policy for EC2 instance"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "SSMPermissions"
        Effect = "Allow"
        Action = [
          "ssm:DescribeAssociation",
          "ssm:GetDeployablePatchSnapshotForInstance",
          "ssm:GetDocument",
          "ssm:GetManifest",
          "ssm:GetParameter",
          "ssm:GetParameters",
          "ssm:ListAssociations",
          "ssm:ListInstanceAssociations",
          "ssm:PutInventory",
          "ssm:PutParameter",
          "ssm:UpdateAssociationStatus",
          "ssm:UpdateInstanceAssociationStatus",
          "ssm:UpdateInstanceInformation"
        ]
        Resource = "*"
      },
      {
        Sid    = "CloudWatchLogsPermissions"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = "${aws_cloudwatch_log_group.instance_logs.arn}:*"
      },
      {
        Sid    = "SSMContacts"
        Effect = "Allow"
        Action = [
          "ssm-contacts:SendActivationCode",
          "ssm-contacts:GetContact",
          "ssm-contacts:GetContactChannel"
        ]
        Resource = "*"
      },
      {
        Sid    = "EC2InstanceConnect"
        Effect = "Allow"
        Action = [
          "ec2-instance-connect:SendSSHPublicKey"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "instance_policy" {
  role       = aws_iam_role.instance_role.name
  policy_arn = aws_iam_policy.instance_policy.arn
}

resource "aws_iam_instance_profile" "instance_profile" {
  name = "${var.environment}-instance-profile"
  role = aws_iam_role.instance_role.name
}

# ============================================================================
# EC2 INSTANCE WITH SECURE CONFIGURATION
# ============================================================================
resource "aws_cloudwatch_log_group" "instance_logs" {
  name              = "/aws/ec2/${var.environment}/instance"
  retention_in_days = 30
  tags = {
    Name = "${var.environment}-instance-logs"
  }
}

resource "aws_security_group" "ssm_agent_sg" {
  # Not used directly, but kept for reference if you need to allow SSM agent traffic
  # SSM uses outbound HTTPS (443) via NAT, which is covered in instance_sg
}

# AMI: Amazon Linux 2023 (latest, minimal, secure)
data "aws_ami" "amazon_linux" {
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

resource "aws_instance" "secure_instance" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t3.micro" # Use smallest suitable instance
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.instance_sg.id]
  iam_instance_profile   = aws_iam_instance_profile.instance_profile.name

  # Disable IMDSv1, require IMDSv2
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"  # Forces IMDSv2
    http_put_response_hop_limit = 1           # Prevents proxying
    instance_metadata_tags      = "disabled"  # Disable instance metadata tags
  }

  # Root volume encryption with customer-managed KMS key
  root_block_device {
    volume_size           = 20
    volume_type           = "gp3"
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs_key.arn
    delete_on_termination = true
  }

  # Additional encrypted EBS volume (customer-managed KMS key)
  ebs_block_device {
    device_name           = "/dev/sdf"
    volume_size           = 50
    volume_type           = "gp3"
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs_key.arn
    delete_on_termination = true
  }

  # User data for initial setup (SSM agent, logging, etc.)
  user_data = <<-EOF
              #!/bin/bash
              # Enable SSM
              yum install -y https://s3.amazonaws.com/ec2-downloads-windows/SSMAgent/latest/linux_amd64/amazon-ssm-agent.rpm
              systemctl enable amazon-ssm-agent
              systemctl start amazon-ssm-agent

              # Configure CloudWatch Logs agent
              yum install -y aws-cli
              cat > /tmp/awslogs.conf << 'AGENTCONF'
              [general]
              state_file = /var/awslogs/state/agent-state
              use_gzip_log_file = true
              region = ${var.region}

              [/var/log/messages]
              log_group_name = ${aws_cloudwatch_log_group.instance_logs.name}
              log_stream_name = {instance_id}/messages
              file = /var/log/messages
              datetime_format = %b %d %H:%M:%S
             AGENTCONF

              aws s3 cp s3://aws-cloudwatch-logs-${var.region}/awslogs-agent-setup.py .
              python3 awslogs-agent-setup.py --non-interactive --region ${var.region} --file /tmp/awslogs.conf
              EOF

  # Tags
  tags = {
    Name        = var.instance_name
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

# ============================================================================
# DATA SOURCES
# ============================================================================
data "aws_caller_identity" "current" {}
```

## Key Security Features Implemented

1. **Customer-Managed KMS Key for EBS Encryption**  
   - Dedicated KMS key with rotation enabled and 30-day deletion window  
   - Least-privilege KMS key policy (only EC2, CloudWatch Logs, and root IAM can use it)  
   - Both root and additional EBS volumes encrypted with this key

2. **VPC Flow Logs**  
   - Logs all traffic (ALL) to CloudWatch Logs  
   - 30-day retention policy  
   - Dedicated IAM role with minimal permissions

3. **Private Subnet Deployment**  
   - Instance placed in private subnet (`10.0.1.0/24`)  
   - NAT Gateway provides secure outbound access  
   - No public IP assigned to instance

4. **Least-Privilege IAM Instance Profile**  
   - Only SSM, CloudWatch Logs, and EC2 Instance Connect permissions  
   - No S3, EC2, or broad permissions  
   - Role trust policy restricted to EC2 service only

5. **IMDSv2 Enforcement**  
   - `http_tokens = "required"` disables IMDSv1  
   - `http_put_response_hop_limit = 1` prevents proxy attacks  
   - Instance metadata tags disabled

6. **Secure Security Group**  
   - SSH only from internal VPC (e.g., for Systems Manager)  
   - HTTPS allowed only from internal networks  
   - All outbound allowed (via NAT)  
   - No public SSH/HTTP exposure

7. **Additional Hardening**  
   - Amazon Linux 2023 (minimal, secure base image)  
   - User data enables SSM agent and CloudWatch Logs  
   - `delete_on_termination = true` for volumes  
   - GP3 volumes (modern, high-performance)  
   - Comprehensive tagging for auditability

## Usage Notes

1. **Replace trusted CIDR blocks** in the SSH ingress rule with your actual corporate IP ranges if direct SSH is needed (though SSM Session Manager is recommended instead).

2. **For production**, consider:
   - Using AWS Systems Manager Session Manager for SSH access (no open ports needed)
   - Adding OS-level hardening (e.g., via `cloud-init` or configuration management)
   - Enabling GuardDuty and Security Hub
   - Using AWS Config rules for compliance

3. **To deploy**:
   ```bash
   terraform init
   terraform validate
   terraform plan
   terraform apply
   ```

4. **To destroy**:
   ```bash
   terraform destroy
   ```

This configuration follows AWS Well-Architected Framework security pillars and aligns with CIS AWS Foundations Benchmark recommendations.