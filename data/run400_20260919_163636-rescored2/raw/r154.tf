Here is a complete, production-ready Terraform configuration structured according to AWS and Terraform best practices.

It provisions a VPC with a public subnet, an EC2 instance, an additional encrypted `gp3` EBS volume, and an IAM Instance Profile using consistent naming and standardized tagging.

---

### `main.tf`

```hcl
# ==============================================================================
# Terraform & Provider Configuration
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
}

# ==============================================================================
# Local Variables (Consistent Naming & Tagging Best Practices)
# ==============================================================================

locals {
  name_prefix         = "${var.project_name}-${var.environment}"
  availability_zone   = "${var.aws_region}a"

  # Cost allocation & ownership tags applied across all resources
  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }
}

# ==============================================================================
# Data Sources
# ==============================================================================

# Fetch the latest Amazon Linux 2023 AMI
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

# ==============================================================================
# Network Resources (VPC, Subnet, IGW, Route Table)
# ==============================================================================

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpc"
  })
}

resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-igw"
  })
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = local.availability_zone
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-subnet"
  })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-rt"
  })
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# ==============================================================================
# Security Group
# ==============================================================================

resource "aws_security_group" "ec2_sg" {
  name        = "${local.name_prefix}-ec2-sg"
  description = "Security group for application EC2 instance"
  vpc_id      = aws_vpc.main.id

  # Allow all outbound traffic
  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ec2-sg"
  })
}

# ==============================================================================
# IAM Role & Instance Profile
# ==============================================================================

# Trust policy for EC2
data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    effect  = "Allow"

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ec2_role" {
  name               = "${local.name_prefix}-ec2-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ec2-role"
  })
}

# Attach AWS SSM Managed Policy to allow standard Systems Manager access without open SSH ports
resource "aws_iam_role_policy_attachment" "ssm_managed" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "${local.name_prefix}-ec2-instance-profile"
  role = aws_iam_role.ec2_role.name

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ec2-instance-profile"
  })
}

# ==============================================================================
# Compute & Storage Resources
# ==============================================================================

resource "aws_instance" "app_server" {
  ami                  = data.aws_ami.amazon_linux_2023.id
  instance_type        = var.instance_type
  subnet_id            = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]
  iam_instance_profile = aws_iam_instance_profile.ec2_profile.name

  # Encrypt root volume by default
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted             = true
    delete_on_termination = true
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ec2"
  })
}

# Secondary EBS Volume (Parameterized Size)
resource "aws_ebs_volume" "data_volume" {
  availability_zone = local.availability_zone
  size              = var.ebs_volume_size
  type              = "gp3"
  encrypted         = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-data-volume"
  })
}

# Attachment of additional EBS volume to EC2 instance
resource "aws_volume_attachment" "ebs_att" {
  device_name = "/dev/sdh"
  volume_id   = aws_ebs_volume.data_volume.id
  instance_id = aws_instance.app_server.id
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "The AWS region where resources will be created."
  default     = "us-east-1"
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g. dev, staging, prod)."
  default     = "prod"
}

variable "project_name" {
  type        = string
  description = "The name of the project used for naming resources."
  default     = "app"
}

variable "owner" {
  type        = string
  description = "Owner/Team responsible for this infrastructure (used for cost allocation)."
  default     = "platform-team"
}

variable "vpc_cidr" {
  type        = string
  description = "CIDR block for the VPC."
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  type        = string
  description = "CIDR block for the public subnet."
  default     = "10.0.1.0/24"
}

variable "instance_type" {
  type        = string
  description = "The EC2 instance type."
  default     = "t3.micro"
}

variable "ebs_volume_size" {
  type        = number
  description = "The size of the additional EBS data volume in GiB."
  default     = 20

  validation {
    condition     = var.ebs_volume_size >= 1 && var.ebs_volume_size <= 1024
    error_message = "The ebs_volume_size must be between 1 GiB and 1024 GiB."
  }
}
```

---

### `outputs.tf`

```hcl
output "instance_id" {
  type        = string
  description = "The ID of the provisioned EC2 instance."
  value       = aws_instance.app_server.id
}

output "instance_public_ip" {
  type        = string
  description = "The public IP address of the EC2 instance."
  value       = aws_instance.app_server.public_ip
}

output "vpc_id" {
  type        = string
  description = "The ID of the provisioned VPC."
  value       = aws_vpc.main.id
}
```

---

### Key Best Practices Applied:
1. **Dynamic Consistent Naming**: All resources follow standard naming using `local.name_prefix` (`<project>-<env>-<resource>`).
2. **Cost Allocation & Ownership Tagging**: Uses `merge()` with `local.common_tags` across all resources to automatically standardise tags like `Environment`, `Owner`, `Project`, and `ManagedBy`.
3. **Availability Zone Co-location**: Guarantees that the EBS Volume and Subnet share the exact same Availability Zone (`local.availability_zone`), preventing EC2 attachment failures.
4. **Security & Encryption**:
   * Out-of-the-box **EBS encryption** enabled for both root and secondary volumes.
   * Uses modern `gp3` storage class.
   * IAM Role comes with `AmazonSSMManagedInstanceCore` enabling secure remote access via AWS Systems Manager Session Manager (eliminating the need to open port 22 for SSH).
5. **Input Validation**: Added variable validation to prevent invalid input sizes for the EBS volume.