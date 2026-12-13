Great request — here’s a clean, production-friendly Terraform setup for an **AWS ElastiCache for Redis** deployment using a replication group (HA), with:

- consistent naming
- descriptive tagging (ownership + cost allocation)
- `node_type` as an input variable
- Redis endpoint exposed as output

You can split this into files as shown.

---

### `versions.tf`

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
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy into."
  type        = string
}

variable "project" {
  description = "Project/application name used for resource naming."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
}

variable "owner" {
  description = "Team or owner responsible for this infrastructure."
  type        = string
}

variable "cost_center" {
  description = "Cost center for allocation and chargeback."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID where Redis will be deployed."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnet IDs for the ElastiCache subnet group."
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to connect to Redis."
  type        = list(string)
}

variable "redis_node_type" {
  description = "ElastiCache node type (e.g. cache.t4g.small, cache.r7g.large)."
  type        = string

  validation {
    condition     = can(regex("^cache\\.", var.redis_node_type))
    error_message = "redis_node_type must start with 'cache.'."
  }
}

variable "redis_engine_version" {
  description = "Redis engine version."
  type        = string
  default     = "7.1"
}

variable "redis_port" {
  description = "Redis port."
  type        = number
  default     = 6379
}

variable "num_cache_clusters" {
  description = "Number of cache nodes (>=2 recommended for HA/failover)."
  type        = number
  default     = 2
}

variable "snapshot_retention_limit" {
  description = "Number of days to retain automatic snapshots."
  type        = number
  default     = 7
}

variable "maintenance_window" {
  description = "Weekly maintenance window (UTC), e.g. sun:03:00-sun:04:00."
  type        = string
  default     = "sun:03:00-sun:04:00"
}

variable "tags" {
  description = "Optional additional tags."
  type        = map(string)
  default     = {}
}
```

---

### `main.tf`

```hcl
provider "aws" {
  region = var.aws_region
}

locals {
  # Keep names consistent and deterministic
  name_prefix = lower("${var.project}-${var.environment}-redis")

  common_tags = merge(
    {
      Name        = local.name_prefix
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
      Service     = "ElastiCache"
    },
    var.tags
  )
}

resource "aws_security_group" "redis" {
  name        = "${local.name_prefix}-sg"
  description = "Security group for ${local.name_prefix}"
  vpc_id      = var.vpc_id

  ingress {
    description = "Redis access"
    from_port   = var.redis_port
    to_port     = var.redis_port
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

  tags = local.common_tags
}

resource "aws_elasticache_subnet_group" "redis" {
  name       = "${local.name_prefix}-subnet-group"
  subnet_ids = var.subnet_ids

  tags = local.common_tags
}

resource "aws_elasticache_parameter_group" "redis" {
  name   = "${local.name_prefix}-params"
  family = "redis7"
  # Add custom Redis params here if needed

  tags = local.common_tags
}

resource "aws_elasticache_replication_group" "redis" {
  replication_group_id       = local.name_prefix
  description                = "Redis replication group for ${var.project} (${var.environment})"
  engine                     = "redis"
  engine_version             = var.redis_engine_version
  node_type                  = var.redis_node_type
  port                       = var.redis_port
  parameter_group_name       = aws_elasticache_parameter_group.redis.name
  subnet_group_name          = aws_elasticache_subnet_group.redis.name
  security_group_ids         = [aws_security_group.redis.id]

  num_cache_clusters         = var.num_cache_clusters
  automatic_failover_enabled = true
  multi_az_enabled           = true

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true

  snapshot_retention_limit   = var.snapshot_retention_limit
  maintenance_window         = var.maintenance_window

  apply_immediately          = false

  tags = local.common_tags
}
```

---

### `outputs.tf`

```hcl
output "redis_primary_endpoint" {
  description = "Primary endpoint address for Redis writes."
  value       = aws_elasticache_replication_group.redis.primary_endpoint_address
}

output "redis_reader_endpoint" {
  description = "Reader endpoint address for Redis read replicas."
  value       = aws_elasticache_replication_group.redis.reader_endpoint_address
}

output "redis_port" {
  description = "Port for Redis connections."
  value       = aws_elasticache_replication_group.redis.port
}
```

---

If you want, I can also provide:
- a `terraform.tfvars` example for dev/prod
- a version using **existing security groups** instead of creating one
- a stricter production variant (KMS key, auth token/Secrets Manager, CloudWatch alarms).