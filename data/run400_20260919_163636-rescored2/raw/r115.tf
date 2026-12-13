Here is a secure, production-ready Terraform configuration for provisioning an Amazon ElastiCache (Redis) replication group adhering to AWS security best practices.

---

### Infrastructure Security Architecture

1. **At-Rest Encryption**: Customer Managed Key (CMK) via AWS KMS.
2. **In-Transit Encryption**: TLS enabled for all inter-node communication and client connections.
3. **Authentication**: Redis `AUTH` token enforced (managed securely via Terraform random string).
4. **Network Isolation**: Placed in private subnets via `aws_elasticache_subnet_group` with no public IP exposure.
5. **Access Control**: Least-privilege Security Group allowing inbound traffic on port `6379` **only** from the Application Tier security group.

---

### Terraform Configuration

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

# ------------------------------------------------------------------------------
# VARIABLES
# ------------------------------------------------------------------------------

variable "vpc_id" {
  type        = string
  description = "The VPC ID where the ElastiCache cluster will be deployed."
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the ElastiCache subnet group."
}

variable "app_security_group_id" {
  type        = string
  description = "Security group ID of the Application Tier allowed to connect to Redis."
}

variable "environment" {
  type        = string
  default     = "production"
  description = "Deployment environment name."
}

# ------------------------------------------------------------------------------
# AUTHENTICATION & ENCRYPTION KEYS
# ------------------------------------------------------------------------------

# Generate a secure, complex AUTH token meeting Redis requirements
resource "random_password" "redis_auth_token" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?" # Excludes '@', '"', '/' per Redis restrictions
}

# Customer Managed KMS Key for Redis At-Rest Encryption
resource "aws_kms_key" "redis_kms" {
  description             = "KMS Key for Redis ElastiCache cluster encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

resource "aws_kms_alias" "redis_kms_alias" {
  name          = "alias/${var.environment}-redis-kms-key"
  target_key_id = aws_kms_key.redis_kms.key_id
}

# ------------------------------------------------------------------------------
# NETWORK SECURITY
# ------------------------------------------------------------------------------

# Dedicated Subnet Group ensuring cluster resides in Private Subnets only
resource "aws_elasticache_subnet_group" "redis_subnet_group" {
  name        = "${var.environment}-redis-private-subnet-group"
  subnet_ids  = var.private_subnet_ids
  description = "Private subnet group for Redis ElastiCache cluster"

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

# Restrictive Security Group: Inbound allowed ONLY from Application Tier SG
resource "aws_security_group" "redis_sg" {
  name        = "${var.environment}-redis-security-group"
  description = "Restrictive access control for ElastiCache Redis cluster"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Allow Redis traffic from Application Tier security group"
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  egress {
    description = "Disallow outbound connections by default (Least Privilege)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [] # No egress rules defined, restricted within VPC
  }

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

# ------------------------------------------------------------------------------
# ELASTICACHE REDIS CLUSTER
# ------------------------------------------------------------------------------

resource "aws_elasticache_replication_group" "redis_cluster" {
  replication_group_id = "${var.environment}-redis-cluster"
  description          = "Encrypted, High-Availability Redis Cluster"
  
  engine               = "redis"
  engine_version       = "7.0"
  node_type            = "cache.m6g.large" # Graviton processor for performance and security
  port                 = 6379

  # High Availability Configuration
  num_cache_clusters         = 2
  automatic_failover_enabled = true
  multi_az_enabled           = true

  # Security Configurations
  subnet_group_name  = aws_elasticache_subnet_group.redis_subnet_group.name
  security_group_ids = [aws_security_group.redis_sg.id]

  # Encryption Configurations
  at_rest_encryption_enabled = true
  kms_key_id                 = aws_kms_key.redis_kms.arn
  transit_encryption_enabled = true
  auth_token                 = random_password.redis_auth_token.result

  # Maintenance & Upgrades
  auto_minor_version_upgrade = true
  maintenance_window         = "sun:03:00-sun:04:00"
  snapshot_window            = "01:00-02:00"
  snapshot_retention_limit   = 7

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

# ------------------------------------------------------------------------------
# OUTPUTS
# ------------------------------------------------------------------------------

output "redis_primary_endpoint" {
  value       = aws_elasticache_replication_group.redis_cluster.primary_endpoint_address
  description = "Primary endpoint address for writes."
}

output "redis_reader_endpoint" {
  value       = aws_elasticache_replication_group.redis_cluster.reader_endpoint_address
  description = "Reader endpoint address for read operations."
}

output "redis_auth_token_secret_name" {
  value       = random_password.redis_auth_token.result
  sensitive   = true
  description = "Generated Redis AUTH Token. Keep sensitive."
}
```

---

### Security Control Explanations

| Security Feature | Implementation Mechanism |
| :--- | :--- |
| **In-Transit Encryption** | Enabled via `transit_encryption_enabled = true`. Enforces TLS endpoints for all data in motion. |
| **At-Rest Encryption** | Enabled via `at_rest_encryption_enabled = true` and configured with a custom customer-managed KMS Key (`aws_kms_key`) with key rotation enabled. |
| **Network Isolation** | Isolated in private subnets using `aws_elasticache_subnet_group`. Redis instances in ElastiCache do not assign public IPs by design, and private subnets prevent IGW routing. |
| **AUTH Authentication** | Utilizes `auth_token` with dynamic, secure generation via `random_password`. Secure connection strings must include this token. |
| **Access Control (SG)** | Ingress on port `6379` is tightly constrained using `security_groups = [var.app_security_group_id]`. Unrestricted CIDR access (`0.0.0.0/0`) is strictly prohibited. |
| **High Availability** | Deployed with `multi_az_enabled = true` and `automatic_failover_enabled = true` to protect against infrastructure disruptions. |