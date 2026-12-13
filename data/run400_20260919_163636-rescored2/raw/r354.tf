Here's a Terraform configuration that provisions an Amazon ElastiCache Redis cluster. This example creates a production-ready cluster with multiple nodes, encryption, backups, and monitoring.

```hcl
# Provider configuration
provider "aws" {
  region = "us-east-1"
}

# VPC and networking setup (required for ElastiCache)
resource "aws_vpc" "example" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "example-vpc"
  }
}

resource "aws_subnet" "example" {
  count                   = 2
  vpc_id                  = aws_vpc.example.id
  cidr_block              = cidrsubnet(aws_vpc.example.cidr_block, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = {
    Name = "example-subnet-${count.index + 1}"
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_security_group" "redis_sg" {
  name        = "redis-cluster-sg"
  description = "Security group for ElastiCache Redis cluster"
  vpc_id      = aws_vpc.example.id

  ingress {
    description = "Redis port"
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    security_groups = [aws_security_group.redis_client_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "redis-cluster-sg"
  }
}

resource "aws_security_group" "redis_client_sg" {
  name        = "redis-client-sg"
  description = "Security group for clients connecting to Redis"
  vpc_id      = aws_vpc.example.id

  tags = {
    Name = "redis-client-sg"
  }
}

# ElastiCache Subnet Group
resource "aws_elasticache_subnet_group" "example" {
  name       = "example-redis-subnet-group"
  subnet_ids = aws_subnet.example[*].id

  tags = {
    Name = "example-redis-subnet-group"
  }
}

# ElastiCache Redis Cluster
resource "aws_elasticache_cluster" "redis" {
  cluster_id           = "example-redis-cluster"
  engine               = "redis"
  node_type            = "cache.r5.large"
  num_cache_nodes      = 2
  parameter_group_name = "default.redis6.x"
  port                 = 6379

  # Networking
  subnet_group_name       = aws_elasticache_subnet_group.example.name
  security_group_ids      = [aws_security_group.redis_sg.id]
  availability_zones      = data.aws_availability_zones.available.names[0] # or use multiple AZs for multi-AZ deployment

  # Backup and maintenance
  maintenance_window = "sun:05:00-sun:06:00"
  snapshot_window    = "03:00-04:00"
  snapshot_retention_limit = 7

  # Security
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  auth_token                 = var.redis_auth_token # Optional: use a secure token

  # Monitoring
  auto_minor_version_upgrade = true
  notification_topic_arn     = aws_sns_topic.redis_alerts.arn

  tags = {
    Name        = "example-redis-cluster"
    Environment = "production"
  }
}

# SNS Topic for notifications
resource "aws_sns_topic" "redis_alerts" {
  name = "redis-alerts-topic"
}

# Variables
variable "redis_auth_token" {
  description = "Auth token for Redis cluster (min 16 chars)"
  type        = string
  sensitive   = true
  default     = null # Set this to a secure value or generate with a tool
}

# Output
output "redis_endpoint" {
  description = "The endpoint of the Redis cluster"
  value       = aws_elasticache_cluster.redis.cache_nodes[0].address
}

output "redis_port" {
  description = "The port of the Redis cluster"
  value       = aws_elasticache_cluster.redis.port
}
```

### Key Features of this Configuration:

1. **VPC & Subnets**: Creates a VPC with two subnets across different AZs for high availability.

2. **Security Groups**:
   - `redis_sg`: Allows inbound traffic on port 6379 only from the client security group.
   - `redis_client_sg`: For your application instances to connect to Redis.

3. **ElastiCache Subnet Group**: Required for placing the cluster in your VPC.

4. **Redis Cluster Configuration**:
   - Uses Redis engine version 6.x (default parameter group).
   - 2 cache nodes (`cache.r5.large`) for high availability.
   - Multi-AZ deployment (by specifying multiple AZs or using `availability_zones` list).
   - At-rest and in-transit encryption enabled.
   - Auth token for authentication (optional but recommended for production).

5. **Backup & Maintenance**:
   - Weekly maintenance window and snapshot window.
   - 7-day snapshot retention.

6. **Monitoring**:
   - Auto minor version upgrades enabled.
   - SNS topic for cluster events.

### To Use:

1. Replace `var.redis_auth_token` with a secure password (min 16 characters) or generate one using a tool like `openssl rand -base64 20`.

2. Adjust `node_type`, `num_cache_nodes`, and region as needed.

3. For production, consider using `aws_elasticache_replication_group` instead of `aws_elasticache_cluster` for Redis Cluster Mode enabled (sharding) or enhanced multi-AZ capabilities.

### Alternative: Redis Cluster Mode Enabled (Sharded)

If you need sharding (Redis Cluster Mode), replace the `aws_elasticache_cluster` resource with:

```hcl
resource "aws_elasticache_replication_group" "redis_cluster_mode" {
  replication_group_id          = "example-redis-cluster-mode"
  description                   = "Redis cluster mode enabled"
  node_type                     = "cache.r5.large"
  num_cache_clusters            = 2
  num_node_groups               = 2  # Number of shards
  port                          = 6379
  parameter_group_name          = "default.redis6.x.cluster.on"
  subnet_group_name             = aws_elasticache_subnet_group.example.name
  security_group_ids            = [aws_security_group.redis_sg.id]
  availability_zones            = data.aws_availability_zones.available.names[0] # or list of AZs

  # Same backup/security settings as above
  at_rest_encryption_enabled    = true
  transit_encryption_enabled    = true
  auth_token                    = var.redis_auth_token
  auto_minor_version_upgrade    = true
  snapshot_window               = "03:00-04:00"
  snapshot_retention_limit      = 7
  maintenance_window            = "sun:05:00-sun:06:00"
  notification_topic_arn        = aws_sns_topic.redis_alerts.arn

  tags = {
    Name = "example-redis-cluster-mode"
  }
}
```

> **Note**: For cluster mode enabled, you must use a parameter group with `.cluster.on` suffix.

Let me know if you need a specific Redis version, multi-AZ setup, or integration with an application (e.g., ECS, EC2).