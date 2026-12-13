**Terraform Configuration: VPC with Public and Private Subnets across Two Availability Zones**
====================================================================================

Below is an example Terraform configuration that provisions a VPC with public and private subnets across two availability zones.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "example_vpc" {
  cidr_block = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "example-vpc"
  }
}

# Create public subnets
resource "aws_subnet" "public_subnet_az1" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = "us-west-2a"

  tags = {
    Name = "public-subnet-az1"
  }
}

resource "aws_subnet" "public_subnet_az2" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = "us-west-2b"

  tags = {
    Name = "public-subnet-az2"
  }
}

# Create private subnets
resource "aws_subnet" "private_subnet_az1" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.3.0/24"
  availability_zone = "us-west-2a"

  tags = {
    Name = "private-subnet-az1"
  }
}

resource "aws_subnet" "private_subnet_az2" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.4.0/24"
  availability_zone = "us-west-2b"

  tags = {
    Name = "private-subnet-az2"
  }
}

# Create an Internet Gateway
resource "aws_internet_gateway" "example_igw" {
  vpc_id = aws_vpc.example_vpc.id

  tags = {
    Name = "example-igw"
  }
}

# Create a NAT Gateway in each AZ
resource "aws_eip" "nat_gw_az1" {
  vpc = true
}

resource "aws_nat_gateway" "nat_gw_az1" {
  allocation_id = aws_eip.nat_gw_az1.id
  subnet_id     = aws_subnet.public_subnet_az1.id

  tags = {
    Name = "nat-gw-az1"
  }
}

resource "aws_eip" "nat_gw_az2" {
  vpc = true
}

resource "aws_nat_gateway" "nat_gw_az2" {
  allocation_id = aws_eip.nat_gw_az2.id
  subnet_id     = aws_subnet.public_subnet_az2.id

  tags = {
    Name = "nat-gw-az2"
  }
}

# Create routes
resource "aws_route_table" "public_route_table" {
  vpc_id = aws_vpc.example_vpc.id

  tags = {
    Name = "public-route-table"
  }
}

resource "aws_route" "public_internet_gateway" {
  route_table_id         = aws_route_table.public_route_table.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.example_igw.id
}

resource "aws_route_table_association" "public_subnet_az1" {
  subnet_id      = aws_subnet.public_subnet_az1.id
  route_table_id = aws_route_table.public_route_table.id
}

resource "aws_route_table_association" "public_subnet_az2" {
  subnet_id      = aws_subnet.public_subnet_az2.id
  route_table_id = aws_route_table.public_route_table.id
}

resource "aws_route_table" "private_route_table_az1" {
  vpc_id = aws_vpc.example_vpc.id

  tags = {
    Name = "private-route-table-az1"
  }
}

resource "aws_route" "private_internet_gateway_az1" {
  route_table_id         = aws_route_table.private_route_table_az1.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.nat_gw_az1.id
}

resource "aws_route_table_association" "private_subnet_az1" {
  subnet_id      = aws_subnet.private_subnet_az1.id
  route_table_id = aws_route_table.private_route_table_az1.id
}

resource "aws_route_table" "private_route_table_az2" {
  vpc_id = aws_vpc.example_vpc.id

  tags = {
    Name = "private-route-table-az2"
  }
}

resource "aws_route" "private_internet_gateway_az2" {
  route_table_id         = aws_route_table.private_route_table_az2.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.nat_gw_az2.id
}

resource "aws_route_table_association" "private_subnet_az2" {
  subnet_id      = aws_subnet.private_subnet_az2.id
  route_table_id = aws_route_table.private_route_table_az2.id
}
```

**Explanation**

*   This Terraform configuration creates:
    *   A VPC with a CIDR block of `10.0.0.0/16`.
    *   Two public subnets and two private subnets, each in a different availability zone (`us-west-2a` and `us-west-2b`).
    *   An Internet Gateway (IGW) for public internet access.
    *   Two NAT Gateways, one in each availability zone, for private subnet internet access.
    *   Route tables and associations for public and private subnets.

**Usage**

1.  Install Terraform and configure your AWS credentials.
2.  Create a new directory for your Terraform project and navigate to it.
3.  Create a file named `main.tf` and paste the provided configuration into it.
4.  Run `terraform init` to initialize the Terraform working directory.
5.  Run `terraform plan` to preview the changes that will be made.
6.  Run `terraform apply` to apply the changes and create the resources.

**Note**: Make sure to replace the region and availability zones with your desired locations. Also, be aware of the costs associated with the resources created by this configuration.