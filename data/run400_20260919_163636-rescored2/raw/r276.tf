```hcl
###############################################################################
# Maplewood Commerce - Secure ElastiCache Redis (Session Store)
# Region: Canada (ca-central-1)
###############################################################################

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = "ca-central-1"
}

###############################################################################
# Inputs
###############################################################################

variable "environment" {
  description = "Environment name (e.g., prod, stage)"
  type        = string
  default     = "prod"
}

variable "vpc_id" {
  description = "VPC ID where Redis will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs for ElastiCache subnet group (>= 2 AZs)"
  type        = list(string)
}

variable "storefront_app_sg_id" {
  description = "Security group ID used by storefront application tier"
  type        = string
}

variable "redis_node_type" {
  description = "ElastiCache node type"
  type        = string
  default     = "cache.r7g.large"
}

###############################################################################
# KMS key for Redis at-rest encryption + log encryption
###############################################################################

resource "aws_kms_key" "redis" {
  description             = "KMS key for Maplewood Redis encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "redis" {
  name          = "alias/maplewood-${var.environment}-redis"
  target_key_id = aws_kms_key.redis.key_id
}

###############################################################################
# Auth token (stored in Secrets Manager)
###############################################################################

resource "random_password" "redis_auth_token" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "redis_auth_token" {
  name                    = "maplewood/${var.environment}/redis/auth-token"
  description             = "AUTH token for Maplewood Redis"
  recovery_window_in_days = 30
  kms_key_id              = aws_kms_key.redis.arn
}

resource "aws_secretsmanager_secret_version" "redis_auth_token" {
  secret_id     = aws_secretsmanager_secret.redis_auth_token.id
  secret_string = random_password.redis_auth_token.result
}

###############################################################################
# Networking controls (private-only, least privilege SG)
###############################################################################

resource "aws_security_group" "redis" {
  name        = "maplewood-${var.environment}-redis-sg"
  description = "Allow Redis only from storefront app tier"
  vpc_id      = var.vpc_id

  ingress {
    description              = "Redis from storefront app SG only"
    from_port                = 6379
    to_port                  = 6379
    protocol                 = "tcp"
    source_security_group_id = var.storefront_app_sg_id
  }

  # Keep egress minimal (stateful SG permits return traffic)
  egress {
    description = "Restricted egress to VPC CIDR"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["10.0.0.0/8"] # replace with your VPC CIDR(s) if stricter
  }

  tags = {
    Name        = "maplewood-${var.environment}-redis-sg"
    Environment = var.environment
    Service     = "storefront-session-cache"
  }
}

resource "aws_elasticache_subnet_group" "redis" {
  name       = "maplewood-${var.environment}-redis-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = {
    Name        = "maplewood-${var.environment}-redis-subnet-group"
    Environment = var.environment
  }
}

###############################################################################
# Logging
###############################################################################

resource "aws_cloudwatch_log_group" "redis_slow_log" {
  name              = "/aws/elasticache/maplewood-${var.environment}-redis/slow-log"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.redis.arn
}

resource "aws_cloudwatch_log_group" "redis_engine_log" {
  name              = "/aws/elasticache/maplewood-${var.environment}-redis/engine-log"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.redis.arn
}

###############################################################################
# Parameter group (explicitly managed baseline)
###############################################################################

resource "aws_elasticache_parameter_group" "redis" {
  name   = "maplewood-${var.environment}-redis7"
  family = "redis7"

  parameter {
    name  = "activedefrag"
    value = "yes"
  }

  parameter {
    name  = "latency-tracking"
    value = "yes"
  }
}

###############################################################################
# Redis replication group (HA, encrypted, private)
###############################################################################

resource "aws_elasticache_replication_group" "redis" {
  replication_group_id       = "maplewood-${var.environment}-storefront"
  description                = "Maplewood storefront session Redis"
  engine                     = "redis"
  engine_version             = "7.1"
  node_type                  = var.redis_node_type
  port                       = 6379
  parameter_group_name       = aws_elasticache_parameter_group.redis.name
  subnet_group_name          = aws_elasticache_subnet_group.redis.name
  security_group_ids         = [aws_security_group.redis.id]

  # HA baseline
  num_node_groups         = 1
  replicas_per_node_group = 1
  automatic_failover_enabled = true
  multi_az_enabled           = true

  # Security baseline
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  auth_token                 = random_password.redis_auth_token.result
  kms_key_id                 = aws_kms_key.redis.arn

  # Ops baseline
  auto_minor_version_upgrade = true
  maintenance_window         = "sun:06:00-sun:08:00"
  snapshot_retention_limit   = 14
  snapshot_window            = "03:00-05:00"
  apply_immediately          = false

  log_delivery_configuration {
    destination_type = "cloudwatch-logs"
    destination      = aws_cloudwatch_log_group.redis_slow_log.name
    log_format       = "json"
    log_type         = "slow-log"
  }

  log_delivery_configuration {
    destination_type = "cloudwatch-logs"
    destination      = aws_cloudwatch_log_group.redis_engine_log.name
    log_format       = "json"
    log_type         = "engine-log"
  }

  tags = {
    Name        = "maplewood-${var.environment}-storefront-redis"
    Environment = var.environment
    DataClass   = "session"
    Owner       = "platform-engineering"
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [
    aws_secretsmanager_secret_version.redis_auth_token
  ]
}

###############################################################################
# Outputs
###############################################################################

output "redis_primary_endpoint" {
  value       = aws_elasticache_replication_group.redis.primary_endpoint_address
  description = "Primary endpoint for writes"
}

output "redis_reader_endpoint" {
  value       = aws_elasticache_replication_group.redis.reader_endpoint_address
  description = "Reader endpoint for reads"
}

output "redis_auth_token_secret_arn" {
  value       = aws_secretsmanager_secret.redis_auth_token.arn
  description = "Secret ARN containing Redis AUTH token"
  sensitive   = true
}
```

### Notes
- This config enforces private networking, TLS in transit, encryption at rest (KMS), AUTH token, HA failover, backups, and centralized logs.
- Replace the SG egress CIDR (`10.0.0.0/8`) with your exact VPC CIDR(s) for stricter control.
- Your app must connect using TLS (`rediss://`) and fetch the token from Secrets Manager.