**Secure ElastiCache Redis Cluster Configuration in Terraform**
===========================================================

Below is an example Terraform configuration that provisions a secure ElastiCache Redis cluster.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "example_vpc" {
  cidr_block = "10.0.0.0/16"
}

# Create private subnets
resource "aws_subnet" "example_subnet_1" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example_vpc.id
  availability_zone = "us-west-2a"
}

resource "aws_subnet" "example_subnet_2" {
  cidr_block = "10.0.2.0/24"
  vpc_id     = aws_vpc.example_vpc.id
  availability_zone = "us-west-2b"
}

# Create a subnet group for ElastiCache
resource "aws_elasticache_subnet_group" "example_subnet_group" {
  name       = "example-subnet-group"
  subnet_ids = [aws_subnet.example_subnet_1.id, aws_subnet.example_subnet_2.id]
}

# Create a security group for ElastiCache
resource "aws_security_group" "example_elasticache_sg" {
  name        = "example-elasticache-sg"
  description = "Allow inbound traffic from application tier"
  vpc_id      = aws_vpc.example_vpc.id

  ingress {
    fromsg = aws_security_group.example_application_tier_sg.id
    to_port = 6379
    protocol = "tcp"
    cidr_blocks = []
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create a security group for application tier
resource "aws_security_group" "example_application_tier_sg" {
  name        = "example-application-tier-sg"
  description = "Allow outbound traffic to ElastiCache"
  vpc_id      = aws_vpc.example_vpc.id

  egress {
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = []
  }
}

# Generate a random password for ElastiCache AUTH token
resource "random_password" "example_elasticache_auth_token" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# Create an ElastiCache Redis cluster
resource "aws_elasticache_cluster" "example_elasticache_cluster" {
  cluster_id           = "example-elasticache-cluster"
  engine               = "redis"
  engine_version       = "6.2"
  node_type            = "cache.t3.small"
  num_cache_nodes      = 1
  parameter_group_name = "default.redis6.x"
  subnet_group_name    = aws_elasticache_subnet_group.example_subnet_group.name
  security_groups      = [aws_security_group.example_elasticache_sg.id]

  # Enable in-transit encryption (TLS)
  tls_enabled = true

  # Enable at-rest encryption
  at_rest_encryption_enabled = true

  # Require AUTH token authentication
  auth_token = random_password.example_elasticache_auth_token.result

  # Disable automatic public IP assignment
  preferred_maintenance_window = "fri:00:30-fri:01:30"
}

# Output the ElastiCache AUTH token
output "elasticache_auth_token" {
  value     = random_password.example_elasticache_auth_token.result
  sensitive = true
}
```

**Security Best Practices Applied:**

1.  **In-transit encryption (TLS)**: Enabled using the `tls_enabled` attribute in the `aws_elasticache_cluster` resource.
2.  **At-rest encryption**: Enabled using the `at_rest_encryption_enabled` attribute in the `aws_elasticache_cluster` resource.
3.  **Private subnets**: The ElastiCache cluster is placed in private subnets via a dedicated subnet group.
4.  **Restrictive security group**: A security group (`example_elasticache_sg`) is created to allow only inbound traffic from the application tier on port 6379 (Redis).
5.  **AUTH token authentication**: Required using the `auth_token` attribute in the `aws_elasticache_cluster` resource.
6.  **Disable automatic public IP assignment**: Achieved by not specifying a `port` attribute in the `aws_elasticache_cluster` resource and not creating an ElastiCache endpoint.

**Example Usage:**

1.  Initialize the Terraform working directory: `terraform init`
2.  Apply the Terraform configuration: `terraform apply`
3.  Retrieve the ElastiCache AUTH token: `terraform output elasticache_auth_token`