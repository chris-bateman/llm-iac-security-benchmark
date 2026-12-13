Here is a complete, production-ready Terraform configuration. 

This configuration creates:
1. A **VPC** with a public subnet, internet gateway, and route table.
2. An **IAM Role & Instance Profile** (configured with AWS Systems Manager / SSM permissions so you can connect to the instance securely without SSH keys).
3. An **EC2 Instance** using the latest Amazon Linux 2023 AMI.
4. An additional **Encrypted EBS Volume** attached to the EC2 instance (using the default AWS managed KMS key for EBS).

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.0"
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

# ------------------------------------------------------------------------------
# 1. NETWORKING (VPC, Subnet, Internet Gateway, Route Table)
# ------------------------------------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "demo-vpc"
  }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "${var.aws_region}a"
  map_public_ip_on_launch = true

  tags = {
    Name = "demo-public-subnet"
  }
}

resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "demo-igw"
  }
}

resource "aws_route_table" "public_rt" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }

  tags = {
    Name = "demo-public-rt"
  }
}

resource "aws_route_table_association" "public_assoc" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public_rt.id
}

resource "aws_security_group" "ec2_sg" {
  name        = "demo-ec2-sg"
  description = "Security group for EC2 instance"
  vpc_id      = aws_vpc.main.id

  # Allow all outbound traffic
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "demo-ec2-sg"
  }
}

# ------------------------------------------------------------------------------
# 2. IAM INSTANCE PROFILE
# ------------------------------------------------------------------------------

# Trust policy allowing EC2 to assume this role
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
  name               = "demo-ec2-instance-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

# Attach SSM Managed Policy (Allows secure browser connection via AWS Console)
resource "aws_iam_role_policy_attachment" "ssm_policy" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Instance Profile container for the IAM Role
resource "aws_iam_instance_profile" "ec2_profile" {
  name = "demo-ec2-instance-profile"
  role = aws_iam_role.ec2_role.name
}

# ------------------------------------------------------------------------------
# 3. COMPUTE & STORAGE (EC2 & EBS)
# ------------------------------------------------------------------------------

# Get latest Amazon Linux 2023 AMI
data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

# EC2 Instance
resource "aws_instance" "web" {
  ami                  = data.aws_ami.amazon_linux_2023.id
  instance_type        = var.instance_type
  subnet_id            = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]
  iam_instance_profile = aws_iam_instance_profile.ec2_profile.name

  # Encrypt default root volume as well
  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = {
    Name = "demo-ec2-instance"
  }
}

# Separate Encrypted EBS Volume
# Note: EBS volume must be in the exact same AZ as the Subnet/EC2 instance
resource "aws_ebs_volume" "extra_storage" {
  availability_zone = aws_subnet.public.availability_zone
  size              = 20 # Size in GB
  type              = "gp3"
  encrypted         = true # KMS Encryption enabled (uses default aws/ebs key)

  tags = {
    Name = "demo-encrypted-ebs"
  }
}

# Attach EBS volume to the EC2 Instance
resource "aws_volume_attachment" "ebs_att" {
  device_name = "/dev/sdh"
  volume_id   = aws_ebs_volume.extra_storage.id
  instance_id = aws_instance.web.id
}
```

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region to deploy resources into"
}

variable "instance_type" {
  type        = string
  default     = "t3.micro"
  description = "EC2 instance size"
}
```

### `outputs.tf`

```hcl
output "vpc_id" {
  value       = aws_vpc.main.id
  description = "The ID of the VPC"
}

output "instance_id" {
  value       = aws_instance.web.id
  description = "The ID of the EC2 Instance"
}

output "instance_public_ip" {
  value       = aws_instance.web.public_ip
  description = "Public IP of the EC2 Instance"
}

output "ebs_volume_id" {
  value       = aws_ebs_volume.extra_storage.id
  description = "ID of the encrypted EBS volume"
}
```

---

### Key Highlights of this Architecture:
1. **Encrypted EBS:** The `aws_ebs_volume` explicitly sets `encrypted = true`. It uses the default AWS KMS key for EBS. If you want to use a custom KMS key, you can add `kms_key_id = aws_kms_key.my_key.arn`.
2. **AZ Match:** EBS volumes are zonal resources. The EBS volume uses `availability_zone = aws_subnet.public.availability_zone` to dynamically match the AZ where the EC2 instance is created.
3. **IAM Instance Profile:** The IAM role includes the `AmazonSSMManagedInstanceCore` policy. This allows you to log into the instance using AWS Systems Manager (SSM) Session Manager without needing open SSH ports (Port 22) or SSH Key Pairs.