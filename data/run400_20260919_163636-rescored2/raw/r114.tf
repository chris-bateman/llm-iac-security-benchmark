Here is a complete Terraform configuration to provision a production-ready AWS ElastiCache Redis cluster using a Replication Group (which supports High Availability and Multi-AZ failover).

This setup includes:
* An **ElastiCache Subnet Group**
* An **ElastiCache Parameter Group**
* A **Security Group** restricting traffic to port 6379
* An **ElastiCache Replication Group** (Redis engine with encryption enabled)

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ------------------------------------------------------------------------------
# Security Group for Redis
# ------------------------------------------------------------------------------
resource "aws_security_group" "redis" {
  name_prefix = "${var.name_prefix}-redis-sg-"
  description = "Security group for ElastiCache Redis cluster"
  vpc_id      = var.vpc_id

  ingress {
    description = "Allow Redis traffic from VPC"
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name_prefix}-redis-sg"
  }
}

# ------------------------------------------------------------------------------
# ElastiCache Subnet Group
# ------------------------------------------------------------------------------
resource "aws_elasticache_subnet_group" "redis" {
  name       = "${var.name_prefix}-redis-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = {
    Name = "${var.name_prefix}-redis-subnet-group"
  }
}

# ------------------------------------------------------------------------------
# ElastiCache Parameter Group
# ------------------------------------------------------------------------------
resource "aws_elasticache_parameter_group" "redis" {
  name   = "${var.name_prefix}-redis7-params"
  family = "redis7"

  # Example parameter: Set memory management policy
  parameter {
    name  = "maxmemory-policy"
    value = "volatile-lru"
  }
}

# ------------------------------------------------------------------------------
# Random Auth Token for In-Transit Encryption
# ------------------------------------------------------------------------------
resource "random_password" "auth_token" {
  length           = 32
  special          = true
  override_special = "!&#$^<>-"
}

# ------------------------------------------------------------------------------
# ElastiCache Redis Replication Group
# ------------------------------------------------------------------------------
resource "aws_elasticache_replication_group" "redis" {
  replication_group_id = "${var.name_prefix}-redis"
  description          = "Managed Redis cluster for ${var.name_prefix}"

  # Engine configuration
  engine               = "redis"
  engine_version       = "7.0"
  node_type            = var.node_type
  num_cache_clusters   = var.num_cache_nodes # 1 Primary + (num_cache_nodes - 1) Replicas
  port                 = 6379

  # Network & Security
  subnet_group_name    = aws_elasticache_subnet_group.redis.name
  security_group_ids   = [aws_security_group.redis.id]
  parameter_group_name = aws_elasticache_parameter_group.redis.name

  # High Availability & Failover
  automatic_failover_enabled = var.num_cache_nodes > 1 ? true : false
  multi_az_enabled           = var.num_cache_nodes > 1 ? true : false

  # Encryption settings
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  auth_token                 = random_password.auth_token.result

  # Maintenance & Backups
  maintenance_window       = "sun:05:00-sun:09:00"
  snapshot_window          = "00:00-03:00"
  snapshot_retention_limit = 7

  tags = {
    Environment = var.environment
    Name        = "${var.name_prefix}-redis"
  }
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region"
}

variable "environment" {
  type        = string
  default     = "production"
  description = "Deployment environment (e.g., dev, staging, prod)"
}

variable "name_prefix" {
  type        = string
  default     = "myapp"
  description = "Prefix appended to resource names"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the Redis cluster will be deployed"
}

variable "vpc_cidr" {
  type        = string
  description = "CIDR block of the VPC to allow ingress traffic"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the ElastiCache Subnet Group"
}

variable "node_type" {
  type        = string
  default     = "cache.t4g.micro" # Cost-effective AWS Graviton instance for testing/small loads
  description = "Compute and memory capacity of the nodes"
}

variable "num_cache_nodes" {
  type        = number
  default     = 2 # 1 Primary + 1 Read Replica
  description = "Number of cache nodes (must be > 1 for Multi-AZ automatic failover)"
}
```

---

### `outputs.tf`

```hcl
output "primary_endpoint_address" {
  value       = aws_elasticache_replication_group.redis.primary_endpoint_address
  description = "The endpoint address of the primary node for write operations."
}

output "reader_endpoint_address" {
  value       = aws_elasticache_replication_group.redis.reader_endpoint_address
  description = "The endpoint address of the read replica(s) for load balanced read operations."
}

output "redis_port" {
  value       = aws_elasticache_replication_group.redis.port
  description = "Port number on which the Redis instances accept connections."
}

output "redis_auth_token" {
  value       = random_password.auth_token.result
  sensitive   = true
  description = "The Redis AUTH password for connection authentication."
}
```

---

### `terraform.tfvars.example` (Usage Example)

Create a file named `terraform.tfvars` with your actual network inputs:

```hcl
aws_region         = "us-east-1"
environment        = "production"
name_prefix        = "my-app"
vpc_id             = "vpc-0123456789abcdef0"
vpc_cidr           = "10.0.0.0/16"
private_subnet_ids = ["subnet-0a1b2c3d4e5f67890", "subnet-0f9e8d7c6b5a43210"]
node_type          = "cache.t4g.small"
num_cache_nodes    = 2
```

---

### Key Features of this Configuration:
1. **High Availability**: Enabled using `num_cache_nodes = 2` with `automatic_failover_enabled` and `multi_az_enabled` set to `true`.
2. **Security & Encryption**: 
   * Encrypted in-transit using TLS (`transit_encryption_enabled = true`).
   * Encrypted at-rest (`at_rest_encryption_enabled = true`).
   * Automatically generates a secure 32-character Redis `AUTH` token using Terraform's `random` provider.
3. **Graviton Performance**: Defaults to `cache.t4g` instance types, offering better price-to-performance over standard x86 instances.
4. **Isolated Networking**: Deploys inside private subnets with a dedicated security group restricting access to port 6379 within your VPC.