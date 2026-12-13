```hcl
############################################
# Terraform + AWS provider
############################################
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

############################################
# Inputs
############################################
variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where Redis will run"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for ElastiCache (no public routing)"
}

variable "app_tier_security_group_id" {
  type        = string
  description = "Security group ID used by the application tier that needs Redis access"
}

variable "redis_auth_token" {
  type        = string
  description = "Redis AUTH token (16-128 chars). Pass securely via CI/CD secret store."
  sensitive   = true
}

variable "redis_node_type" {
  type        = string
  default     = "cache.t4g.small"
  description = "ElastiCache node type"
}

############################################
# KMS key for at-rest encryption
############################################
resource "aws_kms_key" "redis" {
  description             = "KMS key for ElastiCache Redis at-rest encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "redis" {
  name          = "alias/elasticache-redis"
  target_key_id = aws_kms_key.redis.key_id
}

############################################
# Dedicated subnet group (private subnets)
############################################
resource "aws_elasticache_subnet_group" "redis" {
  name       = "redis-private-subnet-group"
  subnet_ids = var.private_subnet_ids
}

############################################
# Restrictive security group
############################################
resource "aws_security_group" "redis" {
  name        = "redis-sg"
  description = "Allow Redis only from application tier SG"
  vpc_id      = var.vpc_id

  ingress {
    description              = "Redis from app tier only"
    from_port                = 6379
    to_port                  = 6379
    protocol                 = "tcp"
    source_security_group_id = var.app_tier_security_group_id
  }

  # Keep egress minimal; adjust if your environment requires more.
  egress {
    description = "VPC-local egress only"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["10.0.0.0/8"]
  }

  tags = {
    Name = "redis-sg"
  }
}

############################################
# Secure Redis replication group
############################################
resource "aws_elasticache_replication_group" "redis" {
  replication_group_id       = "secure-redis"
  description                = "Secure Redis replication group"
  engine                     = "redis"
  engine_version             = "7.1"
  node_type                  = var.redis_node_type
  port                       = 6379

  # HA
  automatic_failover_enabled = true
  multi_az_enabled           = true
  num_node_groups            = 1
  replicas_per_node_group    = 1

  # Security controls requested
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  auth_token                 = var.redis_auth_token
  kms_key_id                 = aws_kms_key.redis.arn

  # Network isolation
  subnet_group_name  = aws_elasticache_subnet_group.redis.name
  security_group_ids = [aws_security_group.redis.id]

  # Operational safeguards
  auto_minor_version_upgrade = true
  snapshot_retention_limit   = 7
  apply_immediately          = false

  tags = {
    Name = "secure-redis"
  }
}
```

### Important note on “disable automatic public IP assignment”
For **ElastiCache**, there is no `assign_public_ip` setting like ECS/EC2.  
Public exposure is prevented by:
1. Using **private subnets** in the subnet group,
2. Not attaching public routing/NAT path for inbound,
3. Restrictive SG ingress (as above).

If you create those subnets in Terraform, ensure:
```hcl
map_public_ip_on_launch = false
```
on subnet resources.