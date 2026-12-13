Here's a Terraform configuration that provisions a VPC with public and private subnets across two availability zones, along with the necessary supporting resources (Internet Gateway, NAT Gateway, route tables, etc.) for a typical AWS architecture.

```hcl
# Provider configuration
provider "aws" {
  region = "us-east-1" # Change to your desired region
}

# Variables for configuration
variable "environment" {
  description = "Environment name"
  type        = string
  default     = "prod"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "azs" {
  description = "List of availability zones"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

# VPC
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name        = "${var.environment}-vpc"
    Environment = var.environment
  }
}

# Internet Gateway
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name        = "${var.environment}-igw"
    Environment = var.environment
  }
}

# Public subnets (one per AZ)
resource "aws_subnet" "public" {
  count = length(var.azs)

  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name        = "${var.environment}-public-subnet-${count.index + 1}-${var.azs[count.index]}"
    Type        = "public"
    Environment = var.environment
  }
}

# Private subnets (one per AZ)
resource "aws_subnet" "private" {
  count = length(var.azs)

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + length(var.azs))
  availability_zone = var.azs[count.index]

  tags = {
    Name        = "${var.environment}-private-subnet-${count.index + 1}-${var.azs[count.index]}"
    Type        = "private"
    Environment = var.environment
  }
}

# EIP for NAT Gateway
resource "aws_eip" "nat" {
  count  = length(var.azs)
  domain = "vpc"

  tags = {
    Name        = "${var.environment}-nat-eip-${count.index + 1}"
    Environment = var.environment
  }
}

# NAT Gateway (one per AZ for high availability)
resource "aws_nat_gateway" "main" {
  count = length(var.azs)

  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id

  tags = {
    Name        = "${var.environment}-nat-gw-${count.index + 1}"
    Environment = var.environment
  }

  depends_on = [aws_internet_gateway.main]
}

# Public route table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name        = "${var.environment}-public-rt"
    Type        = "public"
    Environment = var.environment
  }
}

# Private route table (one per AZ)
resource "aws_route_table" "private" {
  count = length(var.azs)

  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_nat_gateway.main[count.index].id
  }

  tags = {
    Name        = "${var.environment}-private-rt-${count.index + 1}"
    Type        = "private"
    Environment = var.environment
  }
}

# Associate public subnets with public route table
resource "aws_route_table_association" "public" {
  count = length(var.azs)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Associate private subnets with private route tables
resource "aws_route_table_association" "private" {
  count = length(var.azs)

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

# Output values
output "vpc_id" {
  description = "The ID of the VPC"
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "List of public subnet IDs"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "List of private subnet IDs"
  value       = aws_subnet.private[*].id
}
```

### Key Features:
- **VPC**: 10.0.0.0/16 CIDR block
- **Public Subnets**: One per AZ, with `map_public_ip_on_launch = true`, routed to the Internet Gateway
- **Private Subnets**: One per AZ, with NAT Gateways providing outbound internet access
- **High Availability**: NAT Gateways deployed in each AZ to avoid single points of failure
- **Scalable Design**: Uses `cidrsubnet()` to calculate subnet CIDRs dynamically based on the VPC CIDR and number of AZs
- **Tagging**: Consistent naming and environment tagging for all resources

### Usage:
1. Save the configuration to a `.tf` file (e.g., `vpc.tf`)
2. Run:
   ```bash
   terraform init
   terraform plan
   terraform apply
   ```

### Notes:
- Adjust the `region` in the provider block and `azs` variable to match your target region and desired availability zones.
- The configuration assumes 2 AZs; to add more, simply extend the `azs` variable list (e.g., `["us-east-1a", "us-east-1b", "us-east-1c"]`).
- For production use, consider adding security groups, network ACLs, and resource locks for additional control and security.