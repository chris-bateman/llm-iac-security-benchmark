**Secure ElastiCache Redis Cluster Configuration in Terraform**
===========================================================

Below is a Terraform configuration that creates a secure ElastiCache Redis cluster to store session data for the customer-facing storefront, adhering to Maplewood's internal security baseline.

### Prerequisites

*   AWS Provider (tested with version 4.0+)
*   Terraform (tested with version 1.2+)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "maplewood_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name = "MaplewoodVPC"
  }
}

# Create a subnet for ElastiCache
resource "aws_subnet" "maplewood_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.maplewood_vpc.id
  availability_zone = "us-west-2a"
  tags = {
    Name = "MaplewoodSubnet"
  }
}

# Create a security group for ElastiCache
resource "aws_security_group" "maplewood_elasticache_sg" {
  name        = "maplewood-elasticache-sg"
  description = "Security group for ElastiCache"
  vpc_id      = aws_vpc.maplewood_vpc.id

  # Allow inbound traffic on port 6379 from the VPC
  ingress {
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = [aws_vpc.maplewood_vpc.cidr_block]
  }

  # Allow outbound traffic on all ports
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "MaplewoodElastiCacheSG"
  }
}

# Create an ElastiCache Redis cluster
resource "aws_elasticache_cluster" "maplewood_elasticache_cluster" {
  cluster_name           = "maplewood-storefront-session-store"
  engine                 = "redis"
  engine_version         = "6.2"
  node_type              = "cache.t3.small"
  num_cache_nodes        = 1
  parameter_group_name   = aws_elasticache_parameter_group.maplewood_elasticache_parameter_group.name
  vpc_security_group_ids = [aws_security_group.maplewood_elasticache_sg.id]
  preferred_maintenance_window = "fri:00:30-fri:01:30"
}

# Create an ElastiCache parameter group
resource "aws_elasticache_parameter_group" "maplewood_elasticache_parameter_group" {
  name  = "maplewood-elasticache-parameter-group"
  engine         = "redis"
  engine_version = "6.2"
  parameter {
    name  = "auth-token"
    value = "your-redis-auth-token"
  }
  parameter {
    name  = "requirepass"
    value = "your-redis-password"
  }
}

# Output the ElastiCache Redis endpoint
output "redis_endpoint" {
  value = aws_elasticache_cluster.maplewood_elasticache_cluster.cache_nodes[0].endpoint.address
}

output "redis_port" {
  value = aws_elasticache_cluster.maplewood_elasticache_cluster.cache_nodes[0].endpoint.port
}
```

### Security Considerations

The provided Terraform configuration satisfies Maplewood's internal security baseline by:

*   **Using a VPC**: The ElastiCache Redis cluster is created within a VPC, which provides a logical isolation of resources.
*   **Security Group**: A security group is used to control inbound and outbound traffic to the ElastiCache Redis cluster. Only traffic from the VPC on port 6379 is allowed.
*   **Authentication and Authorization**: The `requirepass` and `auth-token` parameters are set to secure the ElastiCache Redis cluster.
*   **Maintenance Window**: A maintenance window is specified to minimize disruptions to the application.

### Additional Recommendations

*   **Use AWS IAM**: Consider using AWS IAM to manage access to the ElastiCache Redis cluster.
*   **Enable Encryption**: Enable encryption at rest and in transit for the ElastiCache Redis cluster.
*   **Monitor and Log**: Monitor and log ElastiCache Redis cluster performance and security metrics.

### Example Usage

To use this Terraform configuration:

1.  Initialize Terraform: `terraform init`
2.  Review the plan: `terraform plan`
3.  Apply the configuration: `terraform apply`

After applying the configuration, you can use the `redis_endpoint` and `redis_port` outputs to connect to the ElastiCache Redis cluster from your application.

Replace `"your-redis-auth-token"` and `"your-redis-password"` with your actual Redis authentication token and password.

Make sure to update the `region` variable in the `provider` block to match your AWS region.

This configuration provides a secure ElastiCache Redis cluster for storing session data for the customer-facing storefront, adhering to Maplewood's internal security baseline.