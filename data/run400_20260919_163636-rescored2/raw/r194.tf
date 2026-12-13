**Terraform Configuration for ElastiCache Redis Cluster**
===========================================================

Below is an example Terraform configuration that provisions an ElastiCache Redis cluster.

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

# Create a subnet for ElastiCache
resource "aws_subnet" "example_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example_vpc.id
  availability_zone = "us-west-2a"
}

# Create a security group for ElastiCache
resource "aws_security_group" "example_sg" {
  name        = "example-sg"
  description = "Allow inbound traffic on port 6379"
  vpc_id      = aws_vpc.example_vpc.id

  ingress {
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create an ElastiCache Redis cluster
resource "aws_elasticache_cluster" "example_cluster" {
  cluster_name           = "example-cluster"
  engine                 = "redis"
  engine_version         = "6.2"
  node_type              = "cache.t3.small"
  num_cache_nodes        = 1
  parameter_group_name   = "default.redis6.x"
  port                   = 6379
  vpc_security_group_ids = [aws_security_group.example_sg.id]
  subnet_ids             = [aws_subnet.example_subnet.id]

  tags = {
    Name        = "example-cluster"
    Environment = "dev"
  }
}

# Output the ElastiCache cluster ID
output "elasticache_cluster_id" {
  value = aws_elasticache_cluster.example_cluster.id
}

# Output the ElastiCache cluster endpoint
output "elasticache_cluster_endpoint" {
  value = aws_elasticache_cluster.example_cluster.cache_nodes[0].address
}
```

### Explanation

*   We start by configuring the AWS provider and specifying the region.
*   We create a VPC and a subnet for our ElastiCache cluster.
*   We create a security group that allows inbound traffic on port 6379 (the default Redis port).
*   We create an ElastiCache Redis cluster with the specified configuration.
*   Finally, we output the ElastiCache cluster ID and endpoint.

### Example Usage

To use this configuration, save it to a file named `main.tf` and run the following commands:

```bash
terraform init
terraform apply
```

This will create the ElastiCache Redis cluster and output the cluster ID and endpoint.

### Notes

*   Make sure to replace the `region`, `engine_version`, `node_type`, and `parameter_group_name` with your desired values.
*   This configuration uses the `t3.small` node type, which is a burstable instance type. For production workloads, consider using a non-burstable instance type.
*   This configuration allows inbound traffic on port 6379 from anywhere. Consider restricting the security group to only allow traffic from your application.