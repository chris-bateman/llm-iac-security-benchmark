Absolutely — below is a **secure, self-contained Terraform configuration** for AWS that matches Thornwood’s baseline-style controls:

- Isolated VPC with private subnet (no public IP exposure)
- EC2 instance for batch simulations
- **Encrypted root + data EBS volumes** (customer-managed KMS key)
- **Scoped IAM instance profile** (SSM management + limited S3/KMS/CloudWatch access)
- No SSH; management via Session Manager
- VPC endpoints for private AWS API access (no NAT/IGW required)

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Company     = "Thornwood Energy"
      Environment = var.environment
      ManagedBy   = "Terraform"
      Workload    = "turbine-batch-simulations"
      DataClass   = "internal"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Latest Amazon Linux 2023 AMI (x86_64)
data "aws_ssm_parameter" "al2023_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

############################
# KMS Keys
############################

resource "aws_kms_key" "ebs" {
  description             = "KMS key for EBS encryption - Thornwood batch simulation"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "ebs_alias" {
  name          = "alias/thornwood-ebs-sim"
  target_key_id = aws_kms_key.ebs.key_id
}

resource "aws_kms_key" "s3" {
  description             = "KMS key for S3 simulation artifacts"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "s3_alias" {
  name          = "alias/thornwood-s3-sim"
  target_key_id = aws_kms_key.s3.key_id
}

############################
# VPC + Private Networking
############################

resource "aws_vpc" "sim" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
}

resource "aws_subnet" "private_a" {
  vpc_id                  = aws_vpc.sim.id
  cidr_block              = var.private_subnet_cidr
  availability_zone       = var.availability_zone
  map_public_ip_on_launch = false
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.sim.id
}

resource "aws_route_table_association" "private_a" {
  subnet_id      = aws_subnet.private_a.id
  route_table_id = aws_route_table.private.id
}

############################
# S3 bucket for simulation I/O
############################

resource "aws_s3_bucket" "artifacts" {
  bucket        = var.artifacts_bucket_name
  force_destroy = false
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket                  = aws_s3_bucket.artifacts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.s3.arn
      sse_algorithm     = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

############################
# Security groups
############################

resource "aws_security_group" "instance" {
  name        = "thornwood-sim-instance-sg"
  description = "No inbound. Egress only HTTPS inside VPC."
  vpc_id      = aws_vpc.sim.id

  ingress = [] # Explicitly no inbound access

  egress {
    description = "HTTPS to VPC endpoints"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
}

resource "aws_security_group" "vpce" {
  name        = "thornwood-vpce-sg"
  description = "Allow endpoint HTTPS from instance SG"
  vpc_id      = aws_vpc.sim.id

  ingress {
    description     = "HTTPS from simulation instance"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.instance.id]
  }

  egress {
    description = "Allow endpoint responses"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

############################
# VPC Endpoints (private API access)
############################

resource "aws_vpc_endpoint" "s3_gateway" {
  vpc_id            = aws_vpc.sim.id
  service_name      = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]
}

resource "aws_vpc_endpoint" "ssm" {
  vpc_id              = aws_vpc.sim.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.ssm"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [aws_subnet.private_a.id]
  security_group_ids  = [aws_security_group.vpce.id]
}

resource "aws_vpc_endpoint" "ssmmessages" {
  vpc_id              = aws_vpc.sim.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.ssmmessages"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [aws_subnet.private_a.id]
  security_group_ids  = [aws_security_group.vpce.id]
}

resource "aws_vpc_endpoint" "ec2messages" {
  vpc_id              = aws_vpc.sim.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.ec2messages"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [aws_subnet.private_a.id]
  security_group_ids  = [aws_security_group.vpce.id]
}

resource "aws_vpc_endpoint" "logs" {
  vpc_id              = aws_vpc.sim.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.logs"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = [aws_subnet.private_a.id]
  security_group_ids  = [aws_security_group.vpce.id]
}

############################
# CloudWatch Log Group
############################

resource "aws_cloudwatch_log_group" "sim" {
  name              = "/thornwood/simulations/instance"
  retention_in_days = 30
  kms_key_id        = aws_kms_key.s3.arn
}

############################
# IAM Role + Instance Profile (scoped)
############################

data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "sim_instance_role" {
  name               = "thornwood-sim-instance-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

# Minimal SSM core permissions (no full admin policy attachment)
data "aws_iam_policy_document" "ssm_core" {
  statement {
    sid    = "SSMCoreChannels"
    effect = "Allow"
    actions = [
      "ssm:UpdateInstanceInformation",
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
      "ec2messages:AcknowledgeMessage",
      "ec2messages:DeleteMessage",
      "ec2messages:FailMessage",
      "ec2messages:GetEndpoint",
      "ec2messages:GetMessages",
      "ec2messages:SendReply"
    ]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "ssm_core" {
  name   = "thornwood-sim-ssm-core"
  policy = data.aws_iam_policy_document.ssm_core.json
}

# Scoped data access (only this bucket/prefix)
data "aws_iam_policy_document" "sim_data_access" {
  statement {
    sid     = "ListArtifactsBucket"
    effect  = "Allow"
    actions = ["s3:ListBucket"]
    resources = [aws_s3_bucket.artifacts.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${var.artifacts_prefix}/*"]
    }
  }

  statement {
    sid    = "ReadWriteArtifactsPrefix"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:AbortMultipartUpload"
    ]
    resources = ["${aws_s3_bucket.artifacts.arn}/${var.artifacts_prefix}/*"]
  }

  statement {
    sid    = "UseS3KmsKey"
    effect = "Allow"
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:GenerateDataKey",
      "kms:DescribeKey"
    ]
    resources = [aws_kms_key.s3.arn]
  }

  statement {
    sid    = "WriteSimulationLogs"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents"
    ]
    resources = ["${aws_cloudwatch_log_group.sim.arn}:*"]
  }
}

resource "aws_iam_policy" "sim_data_access" {
  name   = "thornwood-sim-data-access"
  policy = data.aws_iam_policy_document.sim_data_access.json
}

resource "aws_iam_role_policy_attachment" "attach_ssm_core" {
  role       = aws_iam_role.sim_instance_role.name
  policy_arn = aws_iam_policy.ssm_core.arn
}

resource "aws_iam_role_policy_attachment" "attach_data_access" {
  role       = aws_iam_role.sim_instance_role.name
  policy_arn = aws_iam_policy.sim_data_access.arn
}

resource "aws_iam_instance_profile" "sim" {
  name = "thornwood-sim-instance-profile"
  role = aws_iam_role.sim_instance_role.name
}

############################
# EC2 Instance (private, encrypted)
############################

resource "aws_instance" "sim" {
  ami                         = data.aws_ssm_parameter.al2023_ami.value
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.private_a.id
  vpc_security_group_ids      = [aws_security_group.instance.id]
  iam_instance_profile        = aws_iam_instance_profile.sim.name
  associate_public_ip_address = false

  monitoring = true

  # Enforce IMDSv2
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "disabled"
  }

  # Encrypted root volume
  root_block_device {
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs.arn
    volume_size           = 40
    volume_type           = "gp3"
    delete_on_termination = true
  }

  # Encrypted data volume for simulations
  ebs_block_device {
    device_name           = "/dev/xvdb"
    volume_size           = var.data_volume_size_gb
    volume_type           = "gp3"
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs.arn
    delete_on_termination = true
  }

  # Hardening
  disable_api_termination = true

  user_data = <<-EOF
              #!/bin/bash
              set -euo pipefail

              # Prepare simulation data volume
              mkfs -t xfs /dev/xvdb || true
              mkdir -p /simdata
              mount /dev/xvdb /simdata
              echo "/dev/xvdb /simdata xfs defaults,nofail 0 2" >> /etc/fstab

              # Ensure SSM agent is running
              systemctl enable amazon-ssm-agent
              systemctl restart amazon-ssm-agent
              EOF
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "eu-west-1"
}

variable "environment" {
  description = "Environment tag"
  type        = string
  default     = "prod"
}

variable "availability_zone" {
  description = "AZ for private subnet and instance"
  type        = string
  default     = "eu-west-1a"
}

variable "vpc_cidr" {
  description = "CIDR for simulation VPC"
  type        = string
  default     = "10.42.0.0/16"
}

variable "private_subnet_cidr" {
  description = "CIDR for private subnet"
  type        = string
  default     = "10.42.10.0/24"
}

variable "instance_type" {
  description = "EC2 instance type for batch simulations"
  type        = string
  default     = "c7i.large"
}

variable "data_volume_size_gb" {
  description = "Size of encrypted data EBS volume in GB"
  type        = number
  default     = 200
}

variable "artifacts_bucket_name" {
  description = "Globally unique S3 bucket name for simulation inputs/outputs"
  type        = string
}

variable "artifacts_prefix" {
  description = "Scoped prefix within S3 bucket for this workload"
  type        = string
  default     = "batch-sim"
}
```

---

### `outputs.tf`

```hcl
output "vpc_id" {
  value = aws_vpc.sim.id
}

output "private_subnet_id" {
  value = aws_subnet.private_a.id
}

output "instance_id" {
  value = aws_instance.sim.id
}

output "instance_private_ip" {
  value = aws_instance.sim.private_ip
}

output "artifacts_bucket" {
  value = aws_s3_bucket.artifacts.bucket
}

output "ssm_start_session_command" {
  value = "aws ssm start-session --target ${aws_instance.sim.id} --region ${var.aws_region}"
}
```

---

### `terraform.tfvars` (example)

```hcl
artifacts_bucket_name = "thornwood-sim-artifacts-123456789012-euw1"
```

---

If you want, I can also provide a **hardened “baseline v2”** with:
- VPC Flow Logs to encrypted CloudWatch/S3
- AWS Config rules for drift/compliance
- EBS snapshot policy
- SSM Patch Manager maintenance window
- CIS-aligned CloudWatch alarms for instance behavior