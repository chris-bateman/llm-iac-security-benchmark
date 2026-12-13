Here's a Terraform configuration that provisions a VPC with public and private subnets across two availability zones, following infrastructure best practices:

```hcl
# variables.tf
variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "owner" {
  description = "Owner of the infrastructure (team or individual)"
  type        = string
  default     = "platform-team"
}

variable "project" {
  description = "Project name"
  type        = string
  default     = "network-infrastructure"
}

# main.tf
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

variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

# Get availability zones in the region
data "aws_availability_zones" "available" {
  state = "available"
}

# VPC
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name        = "${var.project}-${var.environment}-vpc"
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    ManagedBy   = "terraform"
  }
}

# Internet Gateway
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name        = "${var.project}-${var.environment}-igw"
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    ManagedBy   = "terraform"
  }
}

# Public Subnets
resource "aws_subnet" "public" {
  count = 2

  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name        = "${var.project}-${var.environment}-public-subnet-${data.aws_availability_zones.available.names[count.index]}"
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    Type        = "public"
    ManagedBy   = "terraform"
  }
}

# Private Subnets
resource "aws_subnet" "private" {
  count = 2

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 2)
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = {
    Name        = "${var.project}-${var.environment}-private-subnet-${data.aws_availability_zones.available.names[count.index]}"
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    Type        = "private"
    ManagedBy   = "terraform"
  }
}

# Public Route Table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name        = "${var.project}-${var.environment}-public-rt"
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    Type        = "public"
    ManagedBy   = "terraform"
  }
}

# Private Route Table
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name        = "${var.project}-${var.environment}-private-rt"
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    Type        = "private"
    ManagedBy   = "terraform"
  }
}

# Public Subnet Associations
resource "aws_route_table_association" "public" {
  count = 2

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private Subnet Associations
resource "aws_route_table_association" "private" {
  count = 2

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# Outputs.tf
output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.main.id
}

output "vpc_cidr_block" {
  description = "CIDR block of the VPC"
  value       = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "List of public subnet IDs"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "List of private subnet IDs"
  value       = aws_subnet.private[*].id
}

output "availability_zones" {
  description = "List of availability zones used"
  value       = data.aws_availability_zones.available.names
}
```

### Key Features and Best Practices Implemented:

1. **Parameterization**:
   - `vpc_cidr` variable allows customization of the VPC CIDR block
   - Environment, owner, and project variables for tagging and cost allocation

2. **Consistent Naming**:
   - All resources follow a consistent naming pattern: `project-environment-resource-type-zone`
   - Example: `myproject-dev-public-subnet-us-east-1a`

3. **Cost Allocation & Ownership Tags**:
   - Standard tags: `Name`, `Environment`, `Owner`, `Project`, `Type`, `ManagedBy`
   - Enables cost tracking and resource ownership identification

4. **High Availability**:
   - Subnets distributed across 2 availability zones
   - Uses `data.aws_availability_zones` to dynamically get available zones

5. **Network Design**:
   - Public subnets with internet gateway and route to 0.0.0.0/0
   - Private subnets without direct internet access (private route table)
   - Public subnets configured with `map_public_ip_on_launch = true`

6. **CIDR Planning**:
   - Uses `cidrsubnet()` function to calculate subnet CIDRs systematically
   - Public subnets: first 2 subnets (e.g., 10.0.0.0/24, 10.0.1.0/24)
   - Private subnets: next 2 subnets (e.g., 10.0.2.0/24, 10.0.3.0/24)

7. **Outputs**:
   - Exposes VPC ID, CIDR, and subnet IDs for use in other modules
   - Includes availability zones for reference

### Usage Example:

```bash
# Initialize and apply
terraform init
terraform apply -var="environment=prod" -var="owner=security-team"

# View outputs
terraform output
```

This configuration is production-ready and follows AWS and Terraform best practices for networking infrastructure.