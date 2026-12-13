# Terraform ElastiCache Redis Configuration

This configuration is split into logical files following Terraform best practices: `versions.tf`, `variables.tf`, `main.tf`, and `outputs.tf`.

## `versions.tf`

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
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into"
  type        = string
  default     = "eu-west-1"
}

variable "project" {
  description = "Project name used for resource naming and tagging"
  type        = string
  default     = "myapp"
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "owner" {
  description = "Team or individual responsible for this resource, used for cost allocation"
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center code for billing/chargeback purposes"
  type        = string
  default     = "CC-0000"
}

variable "node_type" {
  description = "ElastiCache node instance type (e.g. cache.t4g.micro, cache.r6g.large)"
  type        = string
  default     = "cache.t4g.micro"
}

variable "engine_version" {
  description = "Redis engine version"
  type        = string
  default     = "7.1"
}

variable "num_cache_nodes" {
  description = "Number of cache nodes / replicas in the replication group"
  type        = number
  default     = 2

  validation {
    condition     = var.num_cache_nodes >= 1
    error_message = "num_cache_nodes must be at least 1."
  }
}

variable "port" {
  description = "Port on which Redis accepts connections"
  type        = number
  default     = 6379
}

variable "vpc_id" {
  description = "VPC ID in which to deploy the ElastiCache cluster"
  type        = string
}

variable "subnet_ids" {
  description = "List of subnet IDs for the ElastiCache subnet group (should be private subnets)"
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to connect to the Redis cluster"
  type        = list(string)
  default     = []
}

variable "allowed_security_group_ids" {
  description = "Security group IDs allowed to connect to the Redis cluster"
  type        = list(string)
  default     = []
}

variable "at_rest_encryption_enabled" {
  description = "Enable encryption at rest"
  type        = bool
  default     = true
}

variable "transit_encryption_enabled" {
  description = "Enable encryption in transit (TLS)"
  type        = bool
  default     = true
}

variable "automatic_failover_enabled" {
  description = "Enable automatic failover (requires >= 2 cache nodes and Multi-AZ)"
  type        = bool
  default     = true
}

variable "multi_az_enabled" {
  description = "Enable Multi-AZ support"
  type        = bool
  default     = true
}

variable "snapshot_retention_limit" {
  description = "Number of days to retain automatic snapshots (0 disables backups)"
  type        = number
  default     = 7
}

variable "maintenance_window" {
  description = "Weekly time range for maintenance"
  type        = string
  default     = "sun:05:00-sun:07:00"
}

variable "apply_immediately" {
  description = "Whether changes should be applied immediately or during the next maintenance window"
  type        = bool
  default     = false
}

variable "additional_tags" {
  description = "Additional tags to merge with the default tag set"
  type        = map(string)
  default     = {}
}
```

## `main.tf`

```hcl
locals {
  # Consistent naming convention: <project>-<environment>-<resource>
  name_prefix = "${var.project}-${var.environment}"
  cluster_id  = "${local.name_prefix}-redis"

  common_tags = merge(
    {
      Name        = local.cluster_id
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "terraform"
      Service     = "elasticache-redis"
    },
    var.additional_tags
  )
}

# ---------------------------------------------------------------------------
# Subnet Group
# ---------------------------------------------------------------------------
resource "aws_elasticache_subnet_group" "this" {
  name       = "${local.name_prefix}-redis-subnet-group"
  subnet_ids = var.subnet_ids

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# Security Group
# ---------------------------------------------------------------------------
resource "aws_security_group" "redis" {
  name        = "${local.name_prefix}-redis-sg"
  description = "Security group for ${local.cluster_id} ElastiCache Redis cluster"
  vpc_id      = var.vpc_id

  tags = merge(
    local.common_tags,
    { Name = "${local.name_prefix}-redis-sg" }
  )
}

resource "aws_security_group_rule" "ingress_cidr" {
  count             = length(var.allowed_cidr_blocks) > 0 ? 1 : 0
  type              = "ingress"
  from_port         = var.port
  to_port           = var.port
  protocol          = "tcp"
  cidr_blocks       = var.allowed_cidr_blocks
  security_group_id = aws_security_group.redis.id
  description       = "Allow Redis access from specified CIDR blocks"
}

resource "aws_security_group_rule" "ingress_sg" {
  count                    = length(var.allowed_security_group_ids)
  type                     = "ingress"
  from_port                = var.port
  to_port                  = var.port
  protocol                 = "tcp"
  source_security_group_id = var.allowed_security_group_ids[count.index]
  security_group_id        = aws_security_group.redis.id
  description              = "Allow Redis access from trusted security group"
}

resource "aws_security_group_rule" "egress_all" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.redis.id
  description       = "Allow all outbound traffic"
}

# ---------------------------------------------------------------------------
# Parameter Group
# ---------------------------------------------------------------------------
resource "aws_elasticache_parameter_group" "this" {
  name   = "${local.name_prefix}-redis-params"
  family = "redis7"

  parameter {
    name  = "maxmemory-policy"
    value = "allkeys-lru"
  }

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# Random auth token for in-transit encryption (stored in Secrets Manager)
# ---------------------------------------------------------------------------
resource "random_password" "auth_token" {
  count            = var.transit_encryption_enabled ? 1 : 0
  length           = 32
  special          = false # Redis AUTH tokens don't support all special chars
}

resource "aws_secretsmanager_secret" "redis_auth" {
  count       = var.transit_encryption_enabled ? 1 : 0
  name        = "${local.name_prefix}-redis-auth-token"
  description = "Auth token for ${local.cluster_id} Redis cluster"

  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "redis_auth" {
  count         = var.transit_encryption_enabled ? 1 : 0
  secret_id     = aws_secretsmanager_secret.redis_auth[0].id
  secret_string = random_password.auth_token[0].result
}

# ---------------------------------------------------------------------------
# Replication Group (Redis cluster)
# ---------------------------------------------------------------------------
resource "aws_elasticache_replication_group" "this" {
  replication_group_id = local.cluster_id
  description           = "Redis cluster for ${var.project} (${var.environment})"

  engine         = "redis"
  engine_version = var.engine_version
  node_type      = var.node_type
  port           = var.port

  num_cache_clusters = var.num_cache_nodes

  parameter_group_name = aws_elasticache_parameter_group.this.name
  subnet_group_name    = aws_elasticache_subnet_group.this.name
  security_group_ids   = [aws_security_group.redis.id]

  automatic_failover_enabled = var.automatic_failover_enabled
  multi_az_enabled           = var.multi_az_enabled

  at_rest_encryption_enabled = var.at_rest_encryption_enabled
  transit_encryption_enabled = var.transit_encryption_enabled
  auth_token                 = var.transit_encryption_enabled ? random_password.auth_token[0].result : null

  snapshot_retention_limit = var.snapshot_retention_limit
  maintenance_window       = var.maintenance_window
  apply_immediately        = var.apply_immediately

  tags = local.common_tags

  lifecycle {
    ignore_changes = [auth_token] # avoid drift after manual rotation
  }
}
```

## `outputs.tf`

```hcl
output "redis_cluster_id" {
  description = "ID of the ElastiCache Redis replication group"
  value       = aws_elasticache_replication_group.this.id
}

output "redis_primary_endpoint" {
  description = "Primary (writer) endpoint address for the Redis cluster"
  value       = aws_elasticache_replication_group.this.primary_endpoint_address
}

output "redis_reader_endpoint" {
  description = "Reader endpoint address for the Redis cluster (read replicas)"
  value       = aws_elasticache_replication_group.this.reader_endpoint_address
}

output "redis_port" {
  description = "Port on which the Redis cluster listens"
  value       = aws_elasticache_replication_group.this.port
}

output "redis_security_group_id" {
  description = "Security group ID attached to the Redis cluster"
  value       = aws_security_group.redis.id
}

output "redis_auth_secret_arn" {
  description = "ARN of the Secrets Manager secret storing the Redis auth token"
  value       = var.transit_encryption_enabled ? aws_secretsmanager_secret.redis_auth[0].arn : null
}
```

## Example `terraform.tfvars`

```hcl
aws_region  = "eu-west-1"
project     = "orders-service"
environment = "prod"
owner       = "backend-team"
cost_center = "CC-1234"

node_type       = "cache.r6g.large"
num_cache_nodes = 3

vpc_id     = "vpc-0123456789abcdef0"
subnet_ids = ["subnet-aaa111", "subnet-bbb222", "subnet-ccc333"]

allowed_security_group_ids = ["sg-app0123456789"]
```

---

### Best practices applied

| Practice | Implementation |
|---|---|
| **Consistent naming** | `local.name_prefix = "${var.project}-${var.environment}"` used across all resource names |
| **Cost allocation / ownership tags** | `local.common_tags` includes `Project`, `Environment`, `Owner`, `CostCenter`, `ManagedBy`, `Service` — merged with optional `additional_tags` |
| **Parameterized node type** | `var.node_type` with sensible default, easily overridden per environment |
| **Endpoint exposed** | `redis_primary_endpoint` and `redis_reader_endpoint` outputs |
| **Security** | Dedicated security group with least-privilege ingress, encryption at rest/in-transit enabled by default, auth token stored in Secrets Manager (not in state as plaintext output) |
| **High availability** | Multi-AZ and automatic failover enabled by default for prod-like resilience |
| **Validation** | Input validation blocks on `environment` and `num_cache_nodes` to fail fast on misconfiguration |
| **Modularity** | Clean separation of concerns (`versions.tf`, `variables.tf`, `main.tf`, `outputs.tf`) — this can be lifted directly into a reusable module |