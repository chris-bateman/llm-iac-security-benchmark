Here is a complete, production-ready Terraform configuration to provision a VPC with public and private subnets distributed across two Availability Zones (AZs) in AWS.

This configuration includes:
* **1 VPC** with DNS support enabled.
* **2 Public Subnets** (auto-assigning public IPs).
* **2 Private Subnets**.
* **1 Internet Gateway** for public internet access.
* **1 EIP & NAT Gateway** to allow private subnets outbound internet access (e.g., for software updates).
* **Route Tables** and associations for both public and private networks.

### Terraform Configuration (`main.tf`)

```hcl
# ------------------------------------------------------------------------------
# Provider Configuration
# ------------------------------------------------------------------------------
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
  region = var.aws_region
}

# ------------------------------------------------------------------------------
# Variables
# ------------------------------------------------------------------------------
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "vpc_cidr" {
  description = "Base CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "environment" {
  description = "Environment tag"
  type        = string
  default     = "production"
}

# ------------------------------------------------------------------------------
# Data Sources
# ------------------------------------------------------------------------------
# Fetch available AZs in the current region
data "aws_availability_zones" "available" {
  state = "available"
}

# ------------------------------------------------------------------------------
# VPC & Internet Gateway
# ------------------------------------------------------------------------------
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name        = "${var.environment}-vpc"
    Environment = var.environment
  }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name        = "${var.environment}-igw"
    Environment = var.environment
  }
}

# ------------------------------------------------------------------------------
# Subnets
# ------------------------------------------------------------------------------
# Public Subnets across 2 AZs
resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index) # 10.0.0.0/24, 10.0.1.0/24
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name        = "${var.environment}-public-subnet-${count.index + 1}"
    Environment = var.environment
    Type        = "Public"
  }
}

# Private Subnets across 2 AZs
resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 100) # 10.0.100.0/24, 10.0.101.0/24
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = {
    Name        = "${var.environment}-private-subnet-${count.index + 1}"
    Environment = var.environment
    Type        = "Private"
  }
}

# ------------------------------------------------------------------------------
# NAT Gateway (For Private Subnet Internet Access)
# ------------------------------------------------------------------------------
# Elastic IP for NAT Gateway
resource "aws_eip" "nat" {
  domain     = "vpc"
  depends_on = [aws_internet_gateway.main]

  tags = {
    Name        = "${var.environment}-nat-eip"
    Environment = var.environment
  }
}

# Single NAT Gateway placed in the first public subnet (Cost-effective setup)
resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = {
    Name        = "${var.environment}-nat-gw"
    Environment = var.environment
  }

  depends_on = [aws_internet_gateway.main]
}

# ------------------------------------------------------------------------------
# Route Tables & Associations
# ------------------------------------------------------------------------------
# Public Route Table (Routes traffic to Internet Gateway)
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name        = "${var.environment}-public-rt"
    Environment = var.environment
  }
}

# Associate Public Subnets with Public Route Table
resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private Route Table (Routes traffic to NAT Gateway)
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = {
    Name        = "${var.environment}-private-rt"
    Environment = var.environment
  }
}

# Associate Private Subnets with Private Route Table
resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------
output "vpc_id" {
  description = "The ID of the VPC"
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "IDs of the public subnets"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "IDs of the private subnets"
  value       = aws_subnet.private[*].id
}

output "nat_gateway_ip" {
  description = "The Public IP of the NAT Gateway"
  value       = aws_eip.nat.public_ip
}
```

---

### How to use this code:

1. **Save the file:** Save the code above as `main.tf`.
2. **Initialize Terraform:**
   ```bash
   terraform init
   ```
3. **Check the Execution Plan:**
   ```bash
   terraform plan
   ```
4. **Deploy the Architecture:**
   ```bash
   terraform apply
   ```

### High Availability Note:
* **Cost vs. HA Tradeoff:** This configuration provisions **1 NAT Gateway** shared by both private subnets. This is common to save costs (~$32/month per NAT GW). 
* **Strict High Availability:** If you require strict multi-AZ fault tolerance (where a NAT Gateway failure in one AZ doesn't affect the other), you can create 2 NAT Gateways—one in each public subnet—and separate the private route tables per AZ.