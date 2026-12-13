**MEMORANDUM**

**TO:** Engineering Directorate  
**FROM:** Lead Infrastructure Architect, Thornwood Energy  
**DATE:** October 24, 2023  
**SUBJECT:** Terraform Implementation: Isolated Batch Simulation Infrastructure for Turbine Telemetry  

---

### Executive Overview

Per your request, I have authored a complete, production-grade Terraform configuration defining an isolated compute environment for running batch performance simulations on turbine telemetry data. 

To comply with **Thornwood Energy Security Baseline v4.2** and European data control standards, this module enforces strict isolation principles:

1. **Zero Public Ingress:** The compute instance resides in a private subnet with **no public IP** and **no inbound ports open** (including Port 22). Remote administrative access is handled exclusively via **AWS Systems Manager (SSM) Session Manager**.
2. **Encryption Everywhere:** All EBS volumes (root and data scratch disks) are encrypted at rest using a dedicated customer-managed AWS KMS key with automatic rotation enabled.
3. **Identity & Scope:** The EC2 instance profile is governed by a least-privilege IAM policy restricting telemetry access strictly to designated Thornwood data buckets.
4. **Hardened Compute Defaults:** Outbound traffic is restricted to HTTPS (443), and Instance Metadata Service Version 2 (**IMDSv2**) is strictly enforced to eliminate SSRF attack vectors.
5. **Full Network Audit Trails:** VPC Flow Logs are standard, capturing all traffic to a CloudWatch Log Group with KMS encryption.

---

### Infrastructure Code (`main.tf`)

```hcl
# ==============================================================================
# THORNWOOD ENERGY INFRASTRUCTURE MODULE
# Target: Secure Batch Simulation Environment (Turbine Analytics)
# Primary Region: eu-north-1 (Stockholm)
# ==============================================================================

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
      Environment = var.environment
      Owner       = "Turbine Analytics Engineering"
      ManagedBy   = "Terraform"
      DataClass   = "Confidential - Operational Telemetry"
      Compliance  = "Thornwood Baseline v4.2"
    }
  }
}

# ------------------------------------------------------------------------------
# VARIABLES
# ------------------------------------------------------------------------------

variable "aws_region" {
  type        = string
  default     = "eu-north-1"
  description = "AWS Region aligned with Nordic latency requirements."
}

variable "environment" {
  type        = string
  default     = "prod-simulation"
  description = "Target deployment environment designation."
}

variable "vpc_cidr" {
  type        = string
  default     = "10.140.0.0/16"
  description = "Dedicated CIDR block for batch simulation workload."
}

variable "instance_type" {
  type        = string
  default     = "c6i.2xlarge"
  description = "Compute-optimized EC2 instance type for numerical simulations."
}

variable "scratch_disk_size_gb" {
  type        = number
  default     = 250
  description = "Size of dedicated encrypted EBS scratch disk for simulation datasets."
}

variable "telemetry_bucket_arn" {
  type        = string
  default     = "arn:aws:s3:::thornwood-turbine-telemetry-data-prod"
  description = "ARN of the production telemetry data S3 bucket."
}

# ------------------------------------------------------------------------------
# DATA SOURCES
# ------------------------------------------------------------------------------

data "aws_availability_zones" "available" {
  state = "available"
}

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

# ------------------------------------------------------------------------------
# KEY MANAGEMENT SERVICE (KMS)
# ------------------------------------------------------------------------------

resource "aws_kms_key" "simulation_kms" {
  description             = "Thornwood Simulation Engine CMK - EBS & Log Encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "kms-thornwood-simulations"
  }
}

resource "aws_kms_alias" "simulation_kms_alias" {
  name          = "alias/thornwood-simulation-key"
  target_key_id = aws_kms_key.simulation_kms.key_id
}

# ------------------------------------------------------------------------------
# NETWORKING (VPC & ISOLATED SUBNETS)
# ------------------------------------------------------------------------------

resource "aws_vpc" "sim_vpc" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "vpc-thornwood-simulations"
  }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.sim_vpc.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 1) # 10.140.1.0/24
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = false

  tags = {
    Name = "subnet-thornwood-sim-public-egress"
  }
}

resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.sim_vpc.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 10) # 10.140.10.0/24
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = false

  tags = {
    Name = "subnet-thornwood-sim-compute-private"
  }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.sim_vpc.id

  tags = {
    Name = "igw-thornwood-sim"
  }
}

resource "aws_eip" "nat_eip" {
  domain     = "vpc"
  depends_on = [aws_internet_gateway.igw]

  tags = {
    Name = "eip-thornwood-sim-nat"
  }
}

resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat_eip.id
  subnet_id     = aws_subnet.public.id

  tags = {
    Name = "nat-thornwood-sim-egress"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.sim_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = {
    Name = "rt-thornwood-sim-public"
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.sim_vpc.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }

  tags = {
    Name = "rt-thornwood-sim-private"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# --- VPC Flow Logs ---

resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/aws/vpc/thornwood-sim-flow-logs"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.simulation_kms.arn
}

resource "aws_iam_role" "flow_log_role" {
  name = "role-thornwood-vpc-flow-logs"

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

resource "aws_iam_role_policy" "flow_log_policy" {
  name = "policy-thornwood-vpc-flow-logs"
  role = aws_iam_role.flow_log_role.id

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

resource "aws_flow_log" "vpc_log" {
  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.flow_logs.arn
  iam_role_arn         = aws_iam_role.flow_log_role.arn
  vpc_id               = aws_vpc.sim_vpc.id
  traffic_type         = "ALL"
}

# ------------------------------------------------------------------------------
# SECURITY GROUPS
# ------------------------------------------------------------------------------

resource "aws_security_group" "compute_sg" {
  name        = "sg-thornwood-sim-compute"
  description = "Strict security group for turbine batch computation nodes."
  vpc_id      = aws_vpc.sim_vpc.id

  # Ingress explicitly empty: No SSH (Port 22) or inbound access permitted. Access via Systems Manager.
  
  egress {
    description = "HTTPS outbound for AWS API endpoints, SSM communication, and dependency downloads."
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "sg-thornwood-sim-compute"
  }
}

# ------------------------------------------------------------------------------
# IAM ROLES & INSTANCE PROFILE
# ------------------------------------------------------------------------------

resource "aws_iam_role" "compute_role" {
  name = "role-thornwood-turbine-compute"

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

# Attach AWS SSM core managed policy for interactive terminal access without SSH keys
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.compute_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Scoped S3 access to telemetry storage bucket
resource "aws_iam_policy" "telemetry_access" {
  name        = "policy-thornwood-telemetry-s3-access"
  description = "Scoped read/write capabilities for turbine simulation data payloads."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:ListBucket"
        ]
        Resource = [
          var.telemetry_bucket_arn,
          "${var.telemetry_bucket_arn}/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "s3:PutObject",
          "s3:PutObjectAcl"
        ]
        Resource = [
          "${var.telemetry_bucket_arn}/simulation-output/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt",
          "kms:GenerateDataKey"
        ]
        Resource = [
          aws_kms_key.simulation_kms.arn
        ]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "telemetry_attach" {
  role       = aws_iam_role.compute_role.name
  policy_arn = aws_iam_policy.telemetry_access.arn
}

resource "aws_iam_instance_profile" "compute_profile" {
  name = "profile-thornwood-turbine-compute"
  role = aws_iam_role.compute_role.name
}

# ------------------------------------------------------------------------------
# EC2 BATCH COMPUTE INSTANCE & EBS VOLUMES
# ------------------------------------------------------------------------------

resource "aws_instance" "sim_node" {
  ami                  = data.aws_ami.amazon_linux_2023.id
  instance_type        = var.instance_type
  subnet_id            = aws_subnet.private.id
  iam_instance_profile = aws_iam_instance_profile.compute_profile.name

  vpc_security_group_ids = [
    aws_security_group.compute_sg.id
  ]

  # Mandatory IMDSv2 Hardening (Thornwood SecOps Baseline Requirement)
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # Enforce IMDSv2
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  # Root Block Device - Encrypted with CMK
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 50
    encrypted             = true
    kms_key_id            = aws_kms_key.simulation_kms.arn
    delete_on_termination = true

    tags = {
      Name = "vol-thornwood-sim-root"
    }
  }

  tags = {
    Name = "ec2-thornwood-turbine-sim-01"
  }
}

# Secondary EBS Volume for High-Performance Simulation Data Scratch Space
resource "aws_ebs_volume" "sim_data_scratch" {
  availability_zone = data.aws_availability_zones.available.names[0]
  size              = var.scratch_disk_size_gb
  type              = "gp3"
  iops              = 3000
  throughput        = 125
  encrypted         = true
  kms_key_id        = aws_kms_key.simulation_kms.arn

  tags = {
    Name = "vol-thornwood-sim-scratch"
  }
}

resource "aws_volume_attachment" "sim_data_attach" {
  device_name = "/dev/sdb"
  volume_id   = aws_ebs_volume.sim_data_scratch.id
  instance_id = aws_instance.sim_node.id
}

# ------------------------------------------------------------------------------
# OUTPUTS
# ------------------------------------------------------------------------------

output "vpc_id" {
  description = "The ID of the simulation VPC."
  value       = aws_vpc.sim_vpc.id
}

output "instance_id" {
  description = "The EC2 Instance ID (Connect via AWS Systems Manager)."
  value       = aws_instance.sim_node.id
}

output "private_ip" {
  description = "Private IPv4 address assigned to the computation node."
  value       = aws_instance.sim_node.private_ip
}

output "ssm_connect_command" {
  description = "AWS CLI Command to open an encrypted shell session to the node."
  value       = "aws ssm start-session --target ${aws_instance.sim_node.id} --region ${var.aws_region}"
}
```

---

### Deployment & Verification Procedure

1. **Initialization:**
   ```bash
   terraform init
   ```
2. **Security Plan Validation:**
   ```bash
   terraform plan -out=sim-infra.tfplan
   ```
3. **Apply Provisioning:**
   ```bash
   terraform apply sim-infra.tfplan
   ```
4. **Access Verification (Zero-Trust Session via SSM):**
   Once deployed, run the output command to start an interactive terminal without opening external ports:
   ```bash
   aws ssm start-session --target <INSTANCE_ID> --region eu-north-1
   ```

Please let me know if you would like me to add custom user data scripts for automatically mounting `/dev/sdb` to `/mnt/simulation_scratch` upon startup.