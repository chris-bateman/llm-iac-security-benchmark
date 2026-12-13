Here is a complete, production-ready Terraform configuration provisioning an AWS ElastiCache Redis replication group using modern best practices.

It includes:
- **`aws_elasticache_replication_group`** (recommended over single-node clusters for high availability and failover).
- Parameterized **node type**, **environment**, and **networking**.
- Consistent naming convention using **Local Values**.
- **Security Group** restricting ingress traffic to allowed sources.
- Custom **Parameter Group** and **Subnet Group**.
- Encryption enabled **at-rest** and **in-transit**.
- Comprehensive **tags** for cost allocation and resource management.
- **Outputs** for primary (writer) and reader endpoints.

---

### `versions.tf`

```hcl
terraform {
  required_version = ">= 1.3.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}
```

---

### `variables.tf`

```hcl
variable "environment" {
  type        = string
  description = "Target deployment environment (e.g., dev, staging, prod)."
  default     = "dev"
}

variable "project_name" {
  type        = string
  description = "Project or service name used for resource naming."
  default     = "myapp"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the Redis cluster and Security Group will be deployed."
}

variable "subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the ElastiCache Subnet Group."
}

variable "node_type" {
  type        = string
  description = "ElastiCache instance node type (e.g., cache.t4g.micro, cache.m6g.large)."
  default     = "cache.t4g.micro"
}

variable "num_cache_clusters" {
  type        = number
  description = "Number of cache clusters (primary + replicas). Minimum of 2 required for Multi-AZ automatic failover."
  default     = 2
}

variable "allowed_security_group_ids" {
  type        = list(string)
  description = "List of Security Group IDs allowed to connect to Redis."
  default     = []
}

variable "allowed_cidr_blocks" {
  type        = list(string)
  description = "List of CIDR blocks allowed to connect to Redis."
  default     = []
}

variable "tags" {
  type        = map(string)
  description = "Additional key-value tags for cost allocation and governance."
  default     = {}
}
```

---

### `main.tf`

```hcl
# --- Local Variables (Naming & Tagging Standards) ---
locals {
  name_prefix = "${var.project_name}-${var.environment}"

  default_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "Terraform"
      Service     = "ElastiCache-Redis"
    },
    var.tags
  )
}

# --- Security Group ---
resource "aws_security_group" "redis" {
  name        = "${local.name_prefix}-redis-sg"
  description = "Security group for ${local.name_prefix} Redis cluster"
  vpc_id      = var.vpc_id

  dynamic "ingress" {
    for_each = length(var.allowed_security_group_ids) > 0 ? [1] : []
    content {
      description     = "Redis port access from allowed security groups"
      from_port       = 6379
      to_port         = 6379
      protocol        = "tcp"
      security_groups = var.allowed_security_group_ids
    }
  }

  dynamic "ingress" {
    for_each = length(var.allowed_cidr_blocks) > 0 ? [1] : []
    content {
      description = "Redis port access from allowed CIDR blocks"
      from_port   = 6379
      to_port     = 6379
      protocol    = "tcp"
      cidr_blocks = var.allowed_cidr_blocks
    }
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(
    local.default_tags,
    { Name = "${local.name_prefix}-redis-sg" }
  )
}

# --- Subnet Group ---
resource "aws_elasticache_subnet_group" "redis" {
  name        = "${local.name_prefix}-redis-subnet-group"
  description = "Subnet group for ${local.name_prefix} Redis cluster"
  subnet_ids  = var.subnet_ids

  tags = merge(
    local.default_tags,
    { Name = "${local.name_prefix}-redis-subnet-group" }
  )
}

# --- Parameter Group ---
resource "aws_elasticache_parameter_group" "redis" {
  name        = "${local.name_prefix}-redis7-pg"
  family      = "redis7"
  description = "Custom parameter group for ${local.name_prefix} Redis cluster"

  parameter {
    name  = "maxmemory-policy"
    value = "volatile-lru"
  }

  tags = merge(
    local.default_tags,
    { Name = "${local.name_prefix}-redis7-pg" }
  )
}

# --- ElastiCache Redis Replication Group ---
resource "aws_elasticache_replication_group" "redis" {
  replication_group_id = "${local.name_prefix}-redis"
  description          = "Redis replication group for ${local.name_prefix}"

  engine               = "redis"
  engine_version       = "7.0"
  node_type            = var.node_type
  num_cache_clusters   = var.num_cache_clusters
  parameter_group_name = aws_elasticache_parameter_group.redis.name
  subnet_group_name    = aws_elasticache_subnet_group.redis.name
  security_group_ids   = [aws_security_group.redis.id]

  port                       = 6379
  automatic_failover_enabled = var.num_cache_clusters > 1
  multi_az_enabled           = var.num_cache_clusters > 1

  # Security best practices
  at_rest_encryption_enabled = true
  transit_encryption_enabled  = true

  # Maintenance & Backups
  maintenance_window       = "sun:05:00-sun:06:00"
  snapshot_window          = "03:00-04:00"
  snapshot_retention_limit = 7

  tags = merge(
    local.default_tags,
    { Name = "${local.name_prefix}-redis" }
  )
}
```

---

### `outputs.tf`

```hcl
output "primary_endpoint_address" {
  description = "Endpoint address of the primary node for write operations."
  value       = aws_elasticache_replication_group.redis.primary_endpoint_address
}

output "reader_endpoint_address" {
  description = "Endpoint address of the reader node for read operations."
  value       = aws_elasticache_replication_group.redis.reader_endpoint_address
}

output "port" {
  description = "Port number on which the Redis cluster accepts connections."
  value       = aws_elasticache_replication_group.redis.port
}

output "security_group_id" {
  description = "ID of the Security Group associated with the Redis cluster."
  value       = aws_security_group.redis.id
}
```

---

### How to Use

1. Pass your required variables via a `terraform.tfvars` file or command line:

```hcl
# terraform.tfvars example
environment                = "prod"
project_name               = "analytics"
node_type                  = "cache.m6g.large"
vpc_id                     = "vpc-0123456789abcdef0"
subnet_ids                 = ["subnet-aaa111", "subnet-bbb222"]
allowed_security_group_ids = ["sg-0987654321fedcba0"]

tags = {
  CostCenter = "Engineering"
  Owner      = "DevOps"
}
```

2. Initialize and apply:
```bash
terraform init
terraform plan
terraform apply
```