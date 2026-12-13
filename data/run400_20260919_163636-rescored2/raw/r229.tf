**Terraform Configuration: VPC with Public and Private Subnets across Two Availability Zones**
====================================================================================

### Overview

This Terraform configuration provisions a VPC with public and private subnets across two availability zones. It follows general infrastructure best practices by using consistent resource naming, adding tags for cost allocation and ownership, parameterizing the VPC CIDR block as an input variable, and exposing the subnet IDs as outputs.

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Input Variables
variable "vpc_cidr_block" {
  type        = string
  description = "The CIDR block for the VPC"
}

# Create a VPC
resource "aws_vpc" "main" {
  cidr_block = var.vpc_cidr_block
  tags = {
    Name        = "main-vpc"
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Create a list of availability zones
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  # Filter the availability zones to get the first two
  availability_zones = slice(data.aws_availability_zones.available.names, 0, 2)
}

# Create public and private subnets in each availability zone
resource "aws_subnet" "public" {
  count = length(local.availability_zones)

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr_block, 4, count.index + 10)
  availability_zone = local.availability_zones[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name        = "public-subnet-${local.availability_zones[count.index]}"
    Environment = "dev"
    Owner       = "your-team"
  }
}

resource "aws_subnet" "private" {
  count = length(local.availability_zones)

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr_block, 4, count.index + 20)
  availability_zone = local.availability_zones[count.index]

  tags = {
    Name        = "private-subnet-${local.availability_zones[count.index]}"
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Output the subnet IDs
output "public_subnet_ids" {
  value = aws_subnet.public.*.id
}

output "private_subnet_ids" {
  value = aws_subnet.private.*.id
}
```

### Example Usage

To use this configuration, create a `terraform.tfvars` file with the following content:

```terraform
# File: terraform.tfvars

vpc_cidr_block = "10.0.0.0/16"
```

Then, run the following commands to initialize and apply the configuration:

```bash
terraform init
terraform apply
```

This will provision a VPC with public and private subnets across two availability zones. The subnet IDs will be outputted to the console.

### Notes

* This configuration assumes you have the AWS provider configured with the necessary credentials.
* The `vpc_cidr_block` input variable should be set to a valid CIDR block.
* The `aws_availability_zones` data source is used to get a list of available availability zones in the region.
* The `slice` function is used to filter the availability zones to get the first two.
* The `cidrsubnet` function is used to calculate the CIDR blocks for the subnets.
* The `map_public_ip_on_launch` argument is set to `true` for public subnets to enable public IP addresses.