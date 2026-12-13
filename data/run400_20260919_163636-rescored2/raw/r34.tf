# ElastiCache Redis Cluster - Terraform Configuration

This configuration provisions a Redis cluster on AWS ElastiCache with a VPC, subnet group, security group, and parameter group.

## File Structure

```
.
├── main.tf
├── variables.tf
├── outputs.tf
└── terraform.tfvars.example
```

---

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Name prefix used for resource naming"
  type        = string
  default     = "myapp"
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "vpc_id" {
  description = "VPC ID where the cluster will be deployed"
  type        = string
}

variable "subnet_ids" {
  description = "List of subnet IDs for the ElastiCache subnet group"
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to access Redis"
  type        = list(string)
  default     = ["10.0.0.0/16"]
}

variable "node_type" {
  description = "Instance type for the Redis nodes"
  type        = string
  default     = "cache.t3.micro"
}

variable "engine_version" {
  description = "Redis engine version"
  type        = string
  default     = "7.1"
}

variable "port" {
  description = "Port for Redis"
  type        = number
  default     = 6379
}

variable "num_cache_clusters" {
  description = "Number of cache clusters (nodes) in the replication group"
  type        = number
  default     = 2
}

variable "automatic_failover_enabled" {
  description = "Enable automatic failover (requires >=2 nodes and multi-AZ)"
  type        = bool
  default     = true
}

variable "multi_az_enabled" {
  description = "Enable Multi-AZ support"
  type        = bool
  default     = true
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

variable "auth_token" {
  description = "Auth token (password) for Redis AUTH. Required if transit_encryption_enabled is true. Leave null to disable AUTH."
  type        = string
  default     = null
  sensitive   = true
}

variable "snapshot_retention_limit" {
  description = "Number of days to retain automatic snapshots (0 disables backups)"
  type        = number
  default     = 5
}

variable "snapshot_window" {
  description = "Daily time range for automated snapshots (UTC)"
  type        = string
  default     = "03:00-05:00"
}

variable "maintenance_window" {
  description = "Weekly time range for maintenance"
  type        = string
  default     = "mon:05:00-mon:07:00"
}

variable "apply_immediately" {
  description = "Apply changes immediately instead of during maintenance window"
  type        = bool
  default     = false
}

variable "notification_topic_arn" {
  description = "SNS topic ARN for ElastiCache notifications (optional)"
  type        = string
  default     = ""
}

variable "parameter_group_family" {
  description = "Redis parameter group family"
  type        = string
  default     = "redis7"
}

variable "tags" {
  description = "Additional tags to apply to resources"
  type        = map(string)
  default     = {}
}
```

---

## `main.tf`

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

locals {
  name = "${var.project_name}-${var.environment}-redis"

  common_tags = merge(
    {
      Name        = local.name
      Environment = var.environment
      Project     = var.project_name
      ManagedBy   = "terraform"
    },
    var.tags
  )
}

# ---------------------------------------------------------
# Subnet Group
# ---------------------------------------------------------
resource "aws_elasticache_subnet_group" "this" {
  name       = "${local.name}-subnet-group"
  subnet_ids = var.subnet_ids

  tags = local.common_tags
}

# ---------------------------------------------------------
# Security Group
# ---------------------------------------------------------
resource "aws_security_group" "redis" {
  name        = "${local.name}-sg"
  description = "Security group for ${local.name} ElastiCache Redis cluster"
  vpc_id      = var.vpc_id

  ingress {
    description = "Redis access from allowed CIDR blocks"
    from_port   = var.port
    to_port     = var.port
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, { Name = "${local.name}-sg" })
}

# ---------------------------------------------------------
# Parameter Group
# ---------------------------------------------------------
resource "aws_elasticache_parameter_group" "this" {
  name   = "${local.name}-params"
  family = var.parameter_group_family

  parameter {
    name  = "maxmemory-policy"
    value = "allkeys-lru"
  }

  tags = local.common_tags
}

# ---------------------------------------------------------
# Redis Replication Group (Cluster with primary/replica support)
# ---------------------------------------------------------
resource "aws_elasticache_replication_group" "this" {
  replication_group_id = local.name
  description           = "Redis replication group for ${var.project_name} (${var.environment})"

  node_type          = var.node_type
  num_cache_clusters = var.automatic_failover_enabled ? var.num_cache_clusters : 1
  port               = var.port
  engine             = "redis"
  engine_version     = var.engine_version

  parameter_group_name = aws_elasticache_parameter_group.this.name
  subnet_group_name    = aws_elasticache_subnet_group.this.name
  security_group_ids   = [aws_security_group.redis.id]

  automatic_failover_enabled = var.automatic_failover_enabled
  multi_az_enabled           = var.automatic_failover_enabled ? var.multi_az_enabled : false

  at_rest_encryption_enabled = var.at_rest_encryption_enabled
  transit_encryption_enabled = var.transit_encryption_enabled
  auth_token                 = var.transit_encryption_enabled ? var.auth_token : null

  snapshot_retention_limit = var.snapshot_retention_limit
  snapshot_window          = var.snapshot_window
  maintenance_window       = var.maintenance_window

  apply_immediately = var.apply_immediately

  notification_topic_arn = var.notification_topic_arn != "" ? var.notification_topic_arn : null

  tags = local.common_tags

  lifecycle {
    ignore_changes = [
      engine_version, # avoid unwanted diffs on minor version bumps
    ]
  }
}
```

---

## `outputs.tf`

```hcl
output "replication_group_id" {
  description = "ID of the ElastiCache replication group"
  value       = aws_elasticache_replication_group.this.id
}

output "primary_endpoint_address" {
  description = "Address of the primary (writer) endpoint"
  value       = aws_elasticache_replication_group.this.primary_endpoint_address
}

output "reader_endpoint_address" {
  description = "Address of the reader endpoint (if applicable)"
  value       = aws_elasticache_replication_group.this.reader_endpoint_address
}

output "port" {
  description = "Port used by the Redis cluster"
  value       = aws_elasticache_replication_group.this.port
}

output "security_group_id" {
  description = "ID of the security group attached to the Redis cluster"
  value       = aws_security_group.redis.id
}

output "subnet_group_name" {
  description = "Name of the subnet group used"
  value       = aws_elasticache_subnet_group.this.name
}

output "configuration_endpoint" {
  description = "Configuration endpoint (only set when cluster mode is enabled)"
  value       = aws_elasticache_replication_group.this.configuration_endpoint_address
}
```

---

## `terraform.tfvars.example`

```hcl
aws_region   = "us-east-1"
project_name = "myapp"
environment  = "prod"

vpc_id     = "vpc-0123456789abcdef0"
subnet_ids = [
  "subnet-0123456789abcdef0",
  "subnet-0fedcba9876543210"
]

allowed_cidr_blocks = ["10.0.0.0/16"]

node_type          = "cache.r6g.large"
engine_version     = "7.1"
num_cache_clusters = 3

automatic_failover_enabled = true
multi_az_enabled           = true

at_rest_encryption_enabled = true
transit_encryption_enabled = true
auth_token                 = "ChangeMe1234567890!" # use a secrets manager in real usage

snapshot_retention_limit = 7
snapshot_window          = "03:00-05:00"
maintenance_window       = "mon:05:00-mon:07:00"

tags = {
  Owner = "platform-team"
}
```

---

## Usage

```bash
terraform init
terraform plan -var-file="terraform.tfvars"
terraform apply -var-file="terraform.tfvars"
```

## Notes

- **Auth token**: Store `auth_token` in a secrets manager (e.g., AWS Secrets Manager, Vault) rather than plaintext `.tfvars` in production. Consider using `sensitive = true` (already applied) and injecting via environment variable `TF_VAR_auth_token`.
- **Cluster mode**: This example uses a **non-cluster-mode** replication group (single shard, multiple read replicas). To enable **cluster mode** (sharding), add `num_node_groups` and `replicas_per_node_group` arguments instead of `num_cache_clusters`.
- **Multi-AZ / failover**: Requires at least 2 nodes; disabling `automatic_failover_enabled` forces a single-node deployment in this configuration.
- **TLS**: When `transit_encryption_enabled = true`, clients must connect using TLS and provide the `auth_token` as the AUTH password.
- Adjust `parameter_group_family` to match your `engine_version` (e.g., `redis6.x`, `redis7`).