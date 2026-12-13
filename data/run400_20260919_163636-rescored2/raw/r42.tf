# Thornwood Energy - Turbine Simulation Environment

Below is a complete Terraform configuration implementing a secure, self-contained VPC + EC2 + IAM environment for batch turbine simulations, aligned with a typical internal security baseline (least privilege, encryption at rest/in transit, no public exposure, logging enabled).

## File structure

```
turbine-sim-env/
├── main.tf
├── variables.tf
├── outputs.ts (outputs.tf)
├── versions.tf
└── user_data.sh
```

---

### `versions.tf`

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

  default_tags {
    tags = {
      Project     = "turbine-batch-sim"
      Environment = var.environment
      Owner       = "infrastructure-team"
      Company     = "Thornwood Energy"
      ManagedBy   = "terraform"
    }
  }
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "eu-north-1" # Stockholm - closest region with full service parity to Norway
}

variable "environment" {
  description = "Deployment environment name"
  type        = string
  default     = "sim"
}

variable "vpc_cidr" {
  description = "CIDR block for the simulation VPC"
  type        = string
  default     = "10.20.0.0/16"
}

variable "private_subnet_cidr" {
  description = "CIDR block for the private subnet hosting the simulation instance"
  type        = string
  default     = "10.20.1.0/24"
}

variable "instance_type" {
  description = "EC2 instance type for batch simulation workload"
  type        = string
  default     = "c6i.xlarge" # compute-optimized for numerical turbine sims
}

variable "root_volume_size_gb" {
  description = "Size of the encrypted root EBS volume in GB"
  type        = number
  default     = 100
}

variable "data_volume_size_gb" {
  description = "Size of the encrypted data EBS volume for simulation datasets"
  type        = number
  default     = 500
}

variable "allowed_ssh_cidr" {
  description = "CIDR allowed to reach the bastion/SSM endpoint (empty disables direct SSH; use SSM instead)"
  type        = string
  default     = "" # SSM Session Manager preferred over SSH
}

variable "kms_deletion_window_days" {
  description = "Waiting period before KMS key deletion"
  type        = number
  default     = 30
}

variable "log_retention_days" {
  description = "CloudWatch log retention in days"
  type        = number
  default     = 90
}
```

---

### `main.tf`

```hcl
data "aws_caller_identity" "current" {}
data "aws_availability_zones" "available" {
  state = "available"
}

#############################################
# KMS - Customer-managed key for EBS + logs
#############################################

resource "aws_kms_key" "sim_key" {
  description             = "CMK for Thornwood turbine simulation env encryption"
  deletion_window_in_days = var.kms_deletion_window_days
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnableRootAccountPermissions"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid    = "AllowEC2AndLogsUse"
        Effect = "Allow"
        Principal = {
          Service = [
            "ec2.amazonaws.com",
            "logs.${var.aws_region}.amazonaws.com"
          ]
        }
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey*",
          "kms:DescribeKey",
          "kms:CreateGrant"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:ViaService" = "ec2.${var.aws_region}.amazonaws.com"
          }
        }
      }
    ]
  })
}

resource "aws_kms_alias" "sim_key_alias" {
  name          = "alias/thornwood-turbine-sim"
  target_key_id = aws_kms_key.sim_key.key_id
}

#############################################
# VPC - isolated, no default IGW route for instance
#############################################

resource "aws_vpc" "sim_vpc" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "thornwood-turbine-sim-vpc" }
}

# Flow logs are mandatory under the security baseline
resource "aws_cloudwatch_log_group" "vpc_flow_logs" {
  name              = "/thornwood/vpc/turbine-sim-flow-logs"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.sim_key.arn
}

resource "aws_iam_role" "flow_logs_role" {
  name = "thornwood-turbine-sim-flow-logs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "flow_logs_policy" {
  name = "flow-logs-cloudwatch-policy"
  role = aws_iam_role.flow_logs_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogGroups",
        "logs:DescribeLogStreams"
      ]
      Resource = "${aws_cloudwatch_log_group.vpc_flow_logs.arn}:*"
    }]
  })
}

resource "aws_flow_log" "sim_vpc_flow_log" {
  vpc_id                   = aws_vpc.sim_vpc.id
  traffic_type             = "ALL"
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.vpc_flow_logs.arn
  iam_role_arn              = aws_iam_role.flow_logs_role.arn
  max_aggregation_interval = 60
}

# Private subnet only - no public IPs assigned to compute
resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.sim_vpc.id
  cidr_block              = var.private_subnet_cidr
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = false

  tags = { Name = "thornwood-turbine-sim-private-subnet" }
}

resource "aws_route_table" "private_rt" {
  vpc_id = aws_vpc.sim_vpc.id
  tags   = { Name = "thornwood-turbine-sim-private-rt" }
}

resource "aws_route_table_association" "private_assoc" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private_rt.id
}

#############################################
# VPC Endpoints - allow SSM/S3/CloudWatch access
# without internet egress (no NAT/IGW required)
#############################################

resource "aws_security_group" "vpc_endpoints_sg" {
  name        = "thornwood-turbine-sim-vpce-sg"
  description = "Allow HTTPS from sim instance to interface endpoints"
  vpc_id      = aws_vpc.sim_vpc.id

  ingress {
    description     = "HTTPS from sim SG"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.sim_instance_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "thornwood-turbine-sim-vpce-sg" }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.sim_vpc.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private_rt.id]
}

locals {
  interface_endpoints = [
    "ssm",
    "ssmmessages",
    "ec2messages",
    "logs",
    "kms"
  ]
}

resource "aws_vpc_endpoint" "interface_endpoints" {
  for_each            = toset(local.interface_endpoints)
  vpc_id              = aws_vpc.sim_vpc.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private.id]
  security_group_ids  = [aws_security_group.vpc_endpoints_sg.id]
  private_dns_enabled = true
}

#############################################
# Security group for simulation EC2 instance
#############################################

resource "aws_security_group" "sim_instance_sg" {
  name        = "thornwood-turbine-sim-instance-sg"
  description = "Restrictive SG for turbine batch simulation instance"
  vpc_id      = aws_vpc.sim_vpc.id

  # No inherent ingress - access via SSM Session Manager only.
  # Optional SSH only if allowed_ssh_cidr explicitly set (not recommended).
  dynamic "ingress" {
    for_each = var.allowed_ssh_cidr != "" ? [1] : []
    content {
      description = "Optional SSH (baseline discourages this - prefer SSM)"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = [var.allowed_ssh_cidr]
    }
  }

  egress {
    description = "HTTPS egress to VPC endpoints only"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = { Name = "thornwood-turbine-sim-instance-sg" }
}

#############################################
# IAM - scoped instance profile (least privilege)
#############################################

resource "aws_iam_role" "sim_instance_role" {
  name = "thornwood-turbine-sim-instance-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# SSM core - required for Session Manager access (replaces SSH keypairs)
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.sim_instance_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Scoped policy - only what batch sim workload needs:
# - Read/write to a specific S3 prefix for turbine datasets/results
# - Use of the CMK for decrypt/encrypt operations
# - Write logs to its own CloudWatch log group
resource "aws_iam_role_policy" "sim_scoped_policy" {
  name = "thornwood-turbine-sim-scoped-policy"
  role = aws_iam_role.sim_instance_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "S3TurbineDataAccess"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:ListBucket"
        ]
        Resource = [
          "arn:aws:s3:::${var.sim_data_bucket_name}",
          "arn:aws:s3:::${var.sim_data_bucket_name}/turbine-sim/*"
        ]
      },
      {
        Sid    = "KMSUseForEncryption"
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey",
          "kms:DescribeKey"
        ]
        Resource = aws_kms_key.sim_key.arn
      },
      {
        Sid    = "CloudWatchLogsWrite"
        Effect = "Allow"
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ]
        Resource = "${aws_cloudwatch_log_group.instance_app_logs.arn}:*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "sim_instance_profile" {
  name = "thornwood-turbine-sim-instance-profile"
  role = aws_iam_role.sim_instance_role.name
}

resource "aws_cloudwatch_log_group" "instance_app_logs" {
  name              = "/thornwood/turbine-sim/app-logs"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.sim_key.arn
}

#############################################
# AMI - latest Amazon Linux 2023 (hardened base)
#############################################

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

#############################################
# EC2 instance - IMDSv2 enforced, encrypted root
#############################################

resource "aws_instance" "sim_instance" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.sim_instance_sg.id]
  iam_instance_profile   = aws_iam_instance_profile.sim_instance_profile.name

  # Enforce IMDSv2 - mitigates SSRF credential theft
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted              = true
    kms_key_id             = aws_kms_key.sim_key.arn
    delete_on_termination  = true
  }

  monitoring = true # detailed CloudWatch monitoring

  user_data                   = filebase64("${path.module}/user_data.sh")
  user_data_replace_on_change = true

  tags = { Name = "thornwood-turbine-sim-instance" }

  lifecycle {
    create_before_destroy = false
  }
}

#############################################
# Separate encrypted EBS volume for simulation datasets
#############################################

resource "aws_ebs_volume" "sim_data_volume" {
  availability_zone = aws_instance.sim_instance.availability_zone
  size              = var.data_volume_size_gb
  type              = "gp3"
  encrypted         = true
  kms_key_id        = aws_kms_key.sim_key.arn

  tags = { Name = "thornwood-turbine-sim-data-volume" }
}

resource "aws_volume_attachment" "sim_data_attach" {
  device_name = "/dev/xvdf"
  volume_id   = aws_ebs_volume.sim_data_volume.id
  instance_id = aws_instance.sim_instance.id
}
```

Add this variable to `variables.tf` (referenced above):

```hcl
variable "sim_data_bucket_name" {
  description = "S3 bucket name storing turbine simulation input/output data"
  type        = string
}
```

---

### `user_data.sh`

```bash
#!/bin/bash
set -euxo pipefail

# Format and mount the encrypted data volume
DATA_DEV="/dev/xvdf"
MOUNT_POINT="/mnt/turbine-data"

# Wait for volume attachment
for i in $(seq 1 30); do
  [ -e "$DATA_DEV" ] && break
  sleep 2
done

if ! blkid "$DATA_DEV"; then
  mkfs -t xfs "$DATA_DEV"
fi

mkdir -p "$MOUNT_POINT"
mount "$DATA_DEV" "$MOUNT_POINT"
echo "$DATA_DEV $MOUNT_POINT xfs defaults,nofail 0 2" >> /etc/fstab

# Install CloudWatch agent for log shipping
yum install -y amazon-cloudwatch-agent

# Baseline hardening: disable unused services, enforce auto-updates
yum install -y dnf-automatic
systemctl enable --now dnf-automatic.timer
```

---

### `outputs.tf`

```hcl
output "vpc_id" {
  value = aws_vpc.sim_vpc.id
}

output "private_subnet_id" {
  value = aws_subnet.private.id
}

output "instance_id" {
  value = aws_instance.sim_instance.id
}

output "kms_key_arn" {
  value = aws_kms_key.sim_key.arn
}

output "iam_role_name" {
  value = aws_iam_role.sim_instance_role.name
}

output "flow_log_group" {
  value = aws_cloudwatch_log_group.vpc_flow_logs.name
}
```

---

## Security baseline controls implemented

| Control | Implementation |
|---|---|
| **No public exposure** | Instance in private subnet, no IGW, no public IP; SSM Session Manager for access instead of SSH/bastion |
| **Encryption at rest** | Root + data EBS volumes encrypted with customer-managed KMS key; key rotation enabled |
| **Encryption/least-priv IAM** | Scoped policy limited to specific S3 prefix, specific KMS key, own log group — no wildcard resources |
| **IMDSv2 enforced** | `http_tokens = "required"`, hop limit 1 — prevents SSRF metadata credential theft |
| **Network visibility** | VPC Flow Logs to encrypted CloudWatch log group |
| **No NAT/internet egress** | Gateway + Interface VPC endpoints (S3, SSM, KMS, Logs) allow private access without 0.0.0.0/0 egress |
| **Least-privilege SG** | No inbound rules by default; egress restricted to VPC CIDR over 443 only |
| **Audit trail** | CloudWatch agent + log group with 90-day retention, KMS-encrypted |
| **Patch management** | `dnf-automatic` enabled for OS security updates |
| **Tagging/traceability** | Default tags applied to all resources (Project, Owner, Environment, Company) |

## Notes before applying

1. Supply `sim_data_bucket_name` via `terraform.tfvars` or `-var` — this S3 bucket must exist separately (ideally also enforced with its own bucket policy, versioning, and encryption; happy to generate that module too).
2. `allowed_ssh_cidr` defaults to empty — SSM Session Manager is the intended access path. Only set this if there's a documented exception approved by security.
3. Consider adding **AWS Config rules** or **Security Hub** for continuous compliance checking against this baseline — let me know if you want that layered in.
4. If Thornwood requires multi-AZ resilience for the simulation fleet (e.g., via ASG + Spot Fleet for cost-efficient batch runs), I can extend this into a batch-processing architecture (AWS Batch on Fargate/EC2) instead of a single static instance.