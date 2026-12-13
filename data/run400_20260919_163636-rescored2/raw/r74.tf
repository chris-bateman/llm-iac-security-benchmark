# Terraform Configuration: VPC + EC2 with EBS and IAM Instance Profile

This configuration creates a VPC with public subnet, an EC2 instance with an attached EBS volume, and an IAM instance profile, following best practices for naming, tagging, and parameterization.

## File Structure

```
.
├── main.tf
├── variables.tf
├── outputs.tf
├── versions.tf
└── terraform.tfvars.example
```

## `versions.tf`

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
    tags = local.common_tags
  }
}
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project name used for resource naming and tagging"
  type        = string
  default     = "myapp"
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "owner" {
  description = "Owner of the resources, used for cost allocation and accountability"
  type        = string
}

variable "cost_center" {
  description = "Cost center code for billing allocation"
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  description = "CIDR block for the public subnet"
  type        = string
  default     = "10.0.1.0/24"
}

variable "availability_zone" {
  description = "Availability zone for the subnet and instance"
  type        = string
  default     = "us-east-1a"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "ami_id" {
  description = "AMI ID to use for the EC2 instance. If empty, latest Amazon Linux 2023 is used."
  type        = string
  default     = ""
}

variable "key_pair_name" {
  description = "Name of the existing EC2 key pair to attach (optional)"
  type        = string
  default     = null
}

variable "ebs_volume_size" {
  description = "Size (in GiB) of the additional EBS volume attached to the instance"
  type        = number
  default     = 20

  validation {
    condition     = var.ebs_volume_size >= 8 && var.ebs_volume_size <= 16384
    error_message = "EBS volume size must be between 8 and 16384 GiB."
  }
}

variable "ebs_volume_type" {
  description = "Type of the additional EBS volume (gp3, gp2, io1, io2, etc.)"
  type        = string
  default     = "gp3"
}

variable "root_volume_size" {
  description = "Size (in GiB) of the root EBS volume"
  type        = number
  default     = 20
}

variable "allowed_ssh_cidr" {
  description = "CIDR block allowed to SSH into the instance"
  type        = string
  default     = "0.0.0.0/0" # NOTE: restrict this in production
}
```

## `main.tf`

```hcl
locals {
  name_prefix = "${var.project_name}-${var.environment}"

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "Terraform"
  }
}

# ---------------------------------------------------------------------------
# Networking
# ---------------------------------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpc"
  })
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-igw"
  })
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = var.availability_zone
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-subnet"
    Tier = "public"
  })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-rt"
  })
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "instance" {
  name        = "${local.name_prefix}-instance-sg"
  description = "Security group for ${local.name_prefix} EC2 instance"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "SSH access"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ssh_cidr]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-instance-sg"
  })
}

# ---------------------------------------------------------------------------
# AMI lookup (used only if var.ami_id is not supplied)
# ---------------------------------------------------------------------------

data "aws_ami" "amazon_linux" {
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

# ---------------------------------------------------------------------------
# IAM role / instance profile
# ---------------------------------------------------------------------------

resource "aws_iam_role" "instance_role" {
  name = "${local.name_prefix}-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ec2-role"
  })
}

# Baseline managed policy for SSM access (session management, patching, etc.)
resource "aws_iam_role_policy_attachment" "ssm_managed" {
  role       = aws_iam_role.instance_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "instance_profile" {
  name = "${local.name_prefix}-instance-profile"
  role = aws_iam_role.instance_role.name

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-instance-profile"
  })
}

# ---------------------------------------------------------------------------
# EC2 instance
# ---------------------------------------------------------------------------

resource "aws_instance" "main" {
  ami                    = var.ami_id != "" ? var.ami_id : data.aws_ami.amazon_linux.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.instance.id]
  iam_instance_profile    = aws_iam_instance_profile.instance_profile.name
  key_name               = var.key_pair_name

  root_block_device {
    volume_size           = var.root_volume_size
    volume_type            = "gp3"
    delete_on_termination = true
    encrypted              = true

    tags = merge(local.common_tags, {
      Name = "${local.name_prefix}-root-volume"
    })
  }

  metadata_options {
    http_tokens   = "required" # enforce IMDSv2
    http_endpoint = "enabled"
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-instance"
  })
}

# ---------------------------------------------------------------------------
# Additional EBS volume attached to the instance
# ---------------------------------------------------------------------------

resource "aws_ebs_volume" "data" {
  availability_zone = aws_instance.main.availability_zone
  size               = var.ebs_volume_size
  type               = var.ebs_volume_type
  encrypted          = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-data-volume"
  })
}

resource "aws_volume_attachment" "data_attachment" {
  device_name = "/dev/xvdf"
  volume_id   = aws_ebs_volume.data.id
  instance_id = aws_instance.main.id
}
```

## `outputs.tf`

```hcl
output "instance_id" {
  description = "ID of the EC2 instance"
  value       = aws_instance.main.id
}

output "instance_public_ip" {
  description = "Public IP address of the EC2 instance"
  value       = aws_instance.main.public_ip
}

output "instance_private_ip" {
  description = "Private IP address of the EC2 instance"
  value       = aws_instance.main.private_ip
}

output "vpc_id" {
  description = "ID of the created VPC"
  value       = aws_vpc.main.id
}

output "public_subnet_id" {
  description = "ID of the public subnet"
  value       = aws_subnet.public.id
}

output "data_volume_id" {
  description = "ID of the additional EBS data volume attached to the instance"
  value       = aws_ebs_volume.data.id
}

output "iam_instance_profile_name" {
  description = "Name of the IAM instance profile attached to the instance"
  value       = aws_iam_instance_profile.instance_profile.name
}
```

## `terraform.tfvars.example`

```hcl
aws_region          = "us-east-1"
project_name        = "myapp"
environment         = "dev"
owner               = "platform-team"
cost_center         = "CC-1234"
vpc_cidr            = "10.0.0.0/16"
public_subnet_cidr  = "10.0.1.0/24"
availability_zone   = "us-east-1a"
instance_type       = "t3.micro"
ebs_volume_size     = 50
ebs_volume_type     = "gp3"
root_volume_size    = 20
allowed_ssh_cidr    = "203.0.113.0/24" # restrict to your IP range
```

## Key Design Decisions & Best Practices Applied

| Practice | Implementation |
|---|---|
| **Consistent naming** | All resources use a `local.name_prefix` (`<project>-<environment>`) combined with a descriptive suffix, e.g. `myapp-dev-instance-sg`. |
| **Cost allocation & ownership tags** | `common_tags` (Project, Environment, Owner, CostCenter, ManagedBy) applied via `default_tags` on the provider **and** merged into each resource's own tags for the `Name` key. |
| **Parameterized EBS size** | `ebs_volume_size` variable with validation bounds (8–16384 GiB), decoupled from the root volume size. |
| **Security defaults** | Root and data volumes encrypted; IMDSv2 enforced; SSH CIDR is a variable (not hardcoded to `0.0.0.0/0` in practice — flagged in the example). |
| **Least-privilege IAM** | Dedicated role/instance profile per instance rather than reusing a shared role; only attaches `AmazonSSMManagedInstanceCore` by default — extend as needed. |
| **Output exposure** | `instance_id` and related identifiers (VPC, subnet, volume, instance profile) exposed as outputs for downstream consumption or CI/CD pipelines. |
| **Environment validation** | `environment` variable restricted to a known set via `validation` block to prevent typos causing tagging/naming drift. |
| **AMI flexibility** | Defaults to latest Amazon Linux 2023 via a data source, but can be pinned via `ami_id` for reproducibility. |

### Usage

```bash
terraform init
terraform plan -var-file="terraform.tfvars"
terraform apply -var-file="terraform.tfvars"
```

### Suggested Extensions
- Move to a **module-based** structure (`modules/network`, `modules/compute`) if reused across environments.
- Store state remotely (S3 + DynamoDB lock table) rather than locally.
- Add `terraform.tfvars` per environment and use **Terraform workspaces** or separate state files for `dev`/`staging`/`prod`.
- Tighten `allowed_ssh_cidr` and consider removing direct SSH in favor of **AWS Systems Manager Session Manager** (role already includes the required policy).