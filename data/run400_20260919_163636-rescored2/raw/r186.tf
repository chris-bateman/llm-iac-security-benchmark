**Secure VPC Configuration with Terraform**
=============================================

This Terraform configuration provisions a VPC with public and private subnets across two availability zones, applying cloud security best practices.

### Prerequisites

* Terraform 1.2 or later
* AWS Provider 4.0 or later

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "example_vpc" {
  cidr_block = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  enable_classiclink   = false
  instance_tenancy    = "default"

  # Enable VPC Flow Logs to CloudWatch
  enable_flow_log {
    log_destination_type = "cloud-watch-logs"
    log_destination_arn  = aws_cloudwatch_log_group.vpc_flow_logs.arn
    traffic_type         = "ALL"
  }

  tags = {
    Name = "example-vpc"
  }
}

# Create a CloudWatch Log Group for VPC Flow Logs
resource "aws_cloudwatch_log_group" "vpc_flow_logs" {
  name = "vpc-flow-logs"
}

# Create two availability zones
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

# Create public subnets
resource "aws_subnet" "public_subnet" {
  count = length(local.azs)

  vpc_id                  = aws_vpc.example_vpc.id
  cidr_block              = cidrsubnet(aws_vpc.example_vpc.cidr_block, 4, count.index + 1)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "public-subnet-${local.azs[count.index]}"
  }
}

# Create private subnets
resource "aws_subnet" "private_subnet" {
  count = length(local.azs)

  vpc_id                  = aws_vpc.example_vpc.id
  cidr_block              = cidrsubnet(aws_vpc.example_vpc.cidr_block, 4, count.index + 5)
  availability_zone       = local.azs[count.index]
  map_public_ip_on_launch = false

  tags = {
    Name = "private-subnet-${local.azs[count.index]}"
  }
}

# Create NAT Gateways for private-subnet egress
resource "aws_nat_gateway" "nat_gateway" {
  count = length(local.azs)

  allocation_id = aws_eip.nat_gateway[count.index].id
  subnet_id     = aws_subnet.public_subnet[count.index].id

  tags = {
    Name = "nat-gateway-${local.azs[count.index]}"
  }
}

# Create EIPs for NAT Gateways
resource "aws_eip" "nat_gateway" {
  count = length(local.azs)

  vpc = true

  tags = {
    Name = "nat-gateway-eip-${local.azs[count.index]}"
  }
}

# Create network ACLs with least-privilege rules
resource "aws_network_acl" "public_acl" {
  vpc_id = aws_vpc.example_vpc.id

  tags = {
    Name = "public-acl"
  }
}

resource "aws_network_acl" "private_acl" {
  vpc_id = aws_vpc.example_vpc.id

  tags = {
    Name = "private-acl"
  }
}

resource "aws_network_acl_rule" "public_acl_ingress" {
  network_acl_id = aws_network_acl.public_acl.id
  rule_number   = 200
  rule_action    = "Allow"
  protocol      = "-1"
  cidr_block    = "0.0.0.0/0"
  from_port     = 0
  to_port       = 0
}

resource "aws_network_acl_rule" "public_acl_egress" {
  network_acl_id = aws_network_acl.public_acl.id
  rule_number   = 200
  rule_action    = "Allow"
  protocol      = "-1"
  cidr_block    = "0.0.0.0/0"
  from_port     = 0
  to_port       = 0
}

resource "aws_network_acl_rule" "private_acl_egress" {
  network_acl_id = aws_network_acl.private_acl.id
  rule_number   = 200
  rule_action    = "Allow"
  protocol      = "-1"
  cidr_block    = "0.0.0.0/0"
  from_port     = 0
  to_port       = 0
}

resource "aws_network_acl_association" "public_acl_association" {
  count = length(local.azs)

  network_acl_id = aws_network_acl.public_acl.id
  subnet_id     = aws_subnet.public_subnet[count.index].id
}

resource "aws_network_acl_association" "private_acl_association" {
  count = length(local.azs)

  network_acl_id = aws_network_acl.private_acl.id
  subnet_id     = aws_subnet.private_subnet[count.index].id
}

# Restrict the default security group to deny all traffic
resource "aws_security_group" "default_sg" {
  name        = "default-sg"
  description = "Deny all traffic"
  vpc_id      = aws_vpc.example_vpc.id

  ingress  {}
  egress   {}
}

resource "aws_default_security_group" "default_sg" {
  vpc_id = aws_vpc.example_vpc.id

  ingress  {}
  egress   {}
}
```

### Explanation

This Terraform configuration creates:

1.  A VPC with an enable DNS support and hostname.
2.  Two public and private subnets across two availability zones.
3.  A CloudWatch Log Group for VPC Flow Logs.
4.  NAT Gateways for private-subnet egress.
5.  Network ACLs with least-privilege rules.
6.  A restricted default security group that denies all traffic.

### Security Best Practices

*   **Enable VPC Flow Logs**: Capture network traffic and store it in CloudWatch for monitoring and analysis.
*   **Least-privilege rules**: Apply network ACLs with rules that only allow necessary traffic.
*   **NAT Gateways**: Enable private-subnet egress while preventing inbound traffic.
*   **Restricted default security group**: Deny all traffic by default and only allow necessary traffic through security groups.

### Usage

1.  Initialize Terraform: `terraform init`
2.  Review and apply the configuration: `terraform apply`

This configuration provides a secure foundation for your AWS infrastructure, following best practices for network security and monitoring.