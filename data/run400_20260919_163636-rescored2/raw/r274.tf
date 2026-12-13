Here’s a clean Terraform example that provisions an **AWS ElastiCache for Redis** deployment using a **Replication Group** (the standard way to run Redis in ElastiCache).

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
}

# -----------------------------
# Networking for ElastiCache
# -----------------------------

resource "aws_security_group" "redis" {
  name        = "${var.name}-redis-sg"
  description = "Security group for Redis"
  vpc_id      = var.vpc_id

  ingress {
    description = "Redis access"
    from_port   = 6379
    to_port     = 6379
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name}-redis-sg"
  }
}

resource "aws_elasticache_subnet_group" "redis" {
  name       = "${var.name}-redis-subnet-group"
  subnet_ids = var.subnet_ids

  tags = {
    Name = "${var.name}-redis-subnet-group"
  }
}

# -----------------------------
# Redis Replication Group
# -----------------------------
resource "aws_elasticache_replication_group" "redis" {
  replication_group_id          = "${var.name}-redis"
  description                   = "Redis replication group for ${var.name}"

  engine                         = "redis"
  engine_version                 = var.redis_engine_version
  node_type                      = var.node_type
  port                           = 6379
  parameter_group_name           = var.parameter_group_name

  # Single shard (cluster mode disabled), with optional replicas
  num_cache_clusters             = var.num_cache_clusters

  subnet_group_name              = aws_elasticache_subnet_group.redis.name
  security_group_ids             = [aws_security_group.redis.id]

  # Recommended security settings
  at_rest_encryption_enabled     = true
  transit_encryption_enabled     = true
  auto_minor_version_upgrade     = true
  automatic_failover_enabled     = var.num_cache_clusters > 1 ? true : false

  # Maintenance / backup
  maintenance_window             = var.maintenance_window
  snapshot_retention_limit       = var.snapshot_retention_limit
  snapshot_window                = var.snapshot_window

  tags = {
    Name = "${var.name}-redis"
  }
}

output "redis_primary_endpoint" {
  value = aws_elasticache_replication_group.redis.primary_endpoint_address
}

output "redis_reader_endpoint" {
  value = aws_elasticache_replication_group.redis.reader_endpoint_address
}
```

```hcl
# variables.tf
variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  type    = string
  default = "app"
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "allowed_cidr_blocks" {
  type    = list(string)
  default = ["10.0.0.0/16"] # change to your app/network CIDR
}

variable "node_type" {
  type    = string
  default = "cache.t4g.micro"
}

variable "redis_engine_version" {
  type    = string
  default = "7.1"
}

variable "parameter_group_name" {
  type    = string
  default = "default.redis7"
}

variable "num_cache_clusters" {
  type    = number
  default = 2
}

variable "maintenance_window" {
  type    = string
  default = "sun:03:00-sun:04:00"
}

variable "snapshot_retention_limit" {
  type    = number
  default = 7
}

variable "snapshot_window" {
  type    = string
  default = "02:00-03:00"
}
```

```hcl
# terraform.tfvars (example)
aws_region          = "us-east-1"
name                = "myservice"
vpc_id              = "vpc-0123456789abcdef0"
subnet_ids          = ["subnet-aaa", "subnet-bbb", "subnet-ccc"]
allowed_cidr_blocks = ["10.0.1.0/24", "10.0.2.0/24"]
node_type           = "cache.t4g.small"
num_cache_clusters  = 2
```

Then run:

```bash
terraform init
terraform plan
terraform apply
```

If you want, I can also provide a **cluster-mode enabled** version (multiple shards) or a **production-hardened module layout**.