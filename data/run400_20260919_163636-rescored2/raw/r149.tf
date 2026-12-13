Here is a production-ready, modular Terraform configuration that provisions a multi-AZ VPC adhering to infrastructure best practices.

It creates:
- A VPC with a custom CIDR block.
- **2 Public Subnets** (spanning 2 Availability Zones).
- **2 Private Subnets** (spanning 2 Availability Zones).
- **1 Internet Gateway** for public subnets.
- **2 NAT Gateways** (one per AZ) for high-availability outgoing internet access from private subnets.
- Route tables and associations for both public and private networking.
- Consistent resource naming and default tags applied via the AWS Provider.

---

### File 1: `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "The AWS region where resources will be provisioned."
  default     = "us-east-1"
}

variable "vpc_cidr" {
  type        = string
  description = "The IPv4 CIDR block for the VPC."
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrnetmask(var.vpc_cidr))
    error_message = "Must be a valid IPv4 CIDR block string (e.g. 10.0.0.0/16)."
  }
}

variable "project_name" {
  type        = string
  description = "Name of the project, used for resource naming and tagging."
  default     = "infra"
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g. dev, staging, prod)."
  default     = "prod"
}

variable "owner" {
  type        = string
  description = "Owner/Team responsible for this resource, used for cost allocation."
  default     = "platform-team"
}
```

---

### File 2: `main.tf`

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

  # Default tags applied to all provisioned resources for consistent tagging
  default_tags {
    tags = {
      Project     = var.project_name
      Environment = var.environment
      Owner       = var.owner
      ManagedBy   = "Terraform"
    }
  }
}

# Dynamic lookup for available AWS Availability Zones in the region
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name_prefix = "${var.project_name}-${var.environment}"
  az_count    = 2
  azs         = slice(data.aws_availability_zones.available.names, 0, local.az_count)
}

# ------------------------------------------------------------------------------
# VPC & INTERNET GATEWAY
# ------------------------------------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${local.name_prefix}-vpc"
  }
}

resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.name_prefix}-igw"
  }
}

# ------------------------------------------------------------------------------
# SUBNETS
# ------------------------------------------------------------------------------

# Public Subnets (calculated dynamically using cidrsubnet)
resource "aws_subnet" "public" {
  count                   = local.az_count
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index) # e.g. 10.0.0.0/24, 10.0.1.0/24
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "${local.name_prefix}-public-subnet-${count.index + 1}"
    Type = "Public"
  }
}

# Private Subnets
resource "aws_subnet" "private" {
  count                   = local.az_count
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index + 10) # e.g. 10.0.10.0/24, 10.0.11.0/24
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = false

  tags = {
    Name = "${local.name_prefix}-private-subnet-${count.index + 1}"
    Type = "Private"
  }
}

# ------------------------------------------------------------------------------
# NAT GATEWAYS (High Availability: 1 NAT GW per AZ)
# ------------------------------------------------------------------------------

resource "aws_eip" "nat" {
  count  = local.az_count
  domain = "vpc"

  tags = {
    Name = "${local.name_prefix}-eip-${count.index + 1}"
  }

  depends_on = [aws_internet_gateway.gw]
}

resource "aws_nat_gateway" "nat" {
  count         = local.az_count
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id

  tags = {
    Name = "${local.name_prefix}-nat-${count.index + 1}"
  }

  depends_on = [aws_internet_gateway.gw]
}

# ------------------------------------------------------------------------------
# ROUTE TABLES & ASSOCIATIONS
# ------------------------------------------------------------------------------

# Public Route Table (shared across public subnets)
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }

  tags = {
    Name = "${local.name_prefix}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count          = local.az_count
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private Route Tables (1 per AZ for dedicated NAT GW routing)
resource "aws_route_table" "private" {
  count  = local.az_count
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat[count.index].id
  }

  tags = {
    Name = "${local.name_prefix}-private-rt-${count.index + 1}"
  }
}

resource "aws_route_table_association" "private" {
  count          = local.az_count
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}
```

---

### File 3: `outputs.tf`

```hcl
output "vpc_id" {
  description = "The ID of the VPC."
  value       = aws_vpc.main.id
}

output "vpc_cidr_block" {
  description = "The CIDR block assigned to the VPC."
  value       = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "List of IDs of the public subnets."
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "List of IDs of the private subnets."
  value       = aws_subnet.private[*].id
}

output "availability_zones" {
  description = "List of Availability Zones used for subnets."
  value       = local.azs
}
```

---

### Best Practice Features Included:
1. **Dynamic Subnet Math**: Calculates subnets using `cidrsubnet()` functions rather than hardcoding values, preventing overlapping IPs.
2. **Provider Default Tags**: Automatically tags every taggable resource created in AWS with `Project`, `Environment`, `Owner`, and `ManagedBy`.
3. **Multi-AZ NAT High Availability**: Creates dedicated NAT Gateways per AZ to ensure multi-AZ fault tolerance.
4. **Validation Rules**: Includes input validation on `vpc_cidr` to catch formatting errors before plan phase.
5. **Standardized Naming Schema**: Resource names follow a uniform structure (`<project>-<env>-<resource>-<index>`).