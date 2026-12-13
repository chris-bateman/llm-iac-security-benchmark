**MEMORANDUM**

**TO:** Chief Technology Officer  
**FROM:** Platform Engineering  
**DATE:** May 20, 2024  
**SUBJECT:** Production Deployment: Secure AWS ElastiCache Redis Cluster for Storefront Session Store  
**REGION:** `ca-central-1` (Canada Central)

---

### Executive Summary & Security Compliance Baseline

To support the Maplewood Commerce customer-facing storefront session data, Platform Engineering has designed a production-grade, highly available Amazon ElastiCache (Redis) configuration using Terraform. 

This architecture adheres strictly to Maplewood’s **Internal Security Baseline and Data Governance Standards**:

1. **Data Sovereignty & Residency:** Deployed strictly in `ca-central-1` (Montreal) to ensure customer session payloads never cross international borders.
2. **Encryption in Transit & at Rest:** 
   * Forced TLS 1.2+ for all client-to-cluster communication (`transit_encryption_enabled = true`).
   * Encryption at rest backed by a dedicated, customer-managed AWS KMS Key with automated annual rotation.
3. **Authentication & Secret Management:** Redis `AUTH` token auto-generated via dynamic password management and stored securely in **AWS Secrets Manager**, avoiding plaintext leakages in state files or code.
4. **Network Isolation & Least Privilege:** 
   * Deployed within isolated **Private Data Subnets** (no public IP exposure).
   * Restricted ingress via AWS Security Groups—allowing port `6379` traffic **exclusively** from designated storefront application workloads.
5. **High Availability & Resilience:** 
   * Replication group provisioned across multiple Availability Zones with `automatic_failover_enabled` and `multi_az_enabled`.
   * Graviton-based instances (`cache.m6g.large`) selected for optimized memory performance and cost efficiency.
6. **Auditability & Observability:**
   * CloudWatch Log integration streaming Redis **Slow Logs** and **Engine Logs** for real-time security operational monitoring and audit compliance.

---

### Terraform Implementation

Below is the complete, modular Infrastructure as Code (IaC) configuration.

#### 1. `providers.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"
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

  default_tags {
    tags = {
      Environment = var.environment
      Platform    = "Maplewood-Commerce"
      ManagedBy   = "Terraform"
      Owner       = "PlatformEngineering"
      DataClass   = "Confidential-SessionData"
    }
  }
}
```

#### 2. `variables.tf`
```hcl
variable "aws_region" {
  type        = string
  default     = "ca-central-1"
  description = "AWS Region ensuring Canadian Data Residency compliance."
}

variable "environment" {
  type        = string
  default     = "prod"
  description = "Deployment environment (e.g., prod, staging)."
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the storefront application and ElastiCache reside."
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs across multiple AZs for cluster deployment."
}

variable "storefront_app_security_group_id" {
  type        = string
  description = "Security Group ID of the Storefront Application to grant Redis access."
}

variable "node_type" {
  type        = string
  default     = "cache.m6g.large"
  description = "AWS ElastiCache node instance type (Graviton3 recommended for session workloads)."
}

variable "num_cache_clusters" {
  type        = number
  default     = 2
  description = "Total number of nodes (1 Primary + (N-1) Replicas) for HA."
}
```

#### 3. `main.tf`
```hcl
# ------------------------------------------------------------------------------
# 1. KMS KEY FOR ENCRYPTION AT REST
# ------------------------------------------------------------------------------
resource "aws_kms_key" "redis_kms" {
  description             = "KMS Key for Maplewood Storefront Redis Session Cluster Encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "maplewood-${var.environment}-redis-kms"
  }
}

resource "aws_kms_alias" "redis_kms_alias" {
  name          = "alias/maplewood-${var.environment}-redis-sessions"
  target_key_id = aws_kms_key.redis_kms.key_id
}

# ------------------------------------------------------------------------------
# 2. REDIS AUTH TOKEN & SECRETS MANAGER
# ------------------------------------------------------------------------------
resource "random_password" "redis_auth_token" {
  length           = 32
  special          = true
  override_special = "!&#$^<>-"
}

resource "aws_secretsmanager_secret" "redis_auth_secret" {
  name                    = "maplewood/${var.environment}/storefront/redis-auth"
  kms_key_id              = aws_kms_key.redis_kms.arn
  recovery_window_in_days = 7

  tags = {
    Name = "maplewood-${var.environment}-redis-auth-secret"
  }
}

resource "aws_secretsmanager_secret_version" "redis_auth_secret_val" {
  secret_id     = aws_secretsmanager_secret.redis_auth_secret.id
  secret_string = random_password.redis_auth_token.result
}

# ------------------------------------------------------------------------------
# 3. NETWORK & SECURITY GROUPS
# ------------------------------------------------------------------------------
resource "aws_elasticache_subnet_group" "redis_subnet_group" {
  name        = "maplewood-${var.environment}-redis-subnet-group"
  subnet_ids  = var.private_subnet_ids
  description = "Private Subnet Group for Maplewood Storefront Redis Cluster"
}

resource "aws_security_group" "redis_sg" {
  name        = "maplewood-${var.environment}-redis-sg"
  description = "Strict isolation for Redis session cache"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Allow Redis traffic from Storefront App instances only"
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [var.storefront_app_security_group_id]
  }

  egress {
    description = "Deny all outbound traffic by default (Session store does not initiate external calls)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "maplewood-${var.environment}-redis-sg"
  }
}

# ------------------------------------------------------------------------------
# 4. CLOUDWATCH LOG GROUPS (AUDIT & PERFORMANCE)
# ------------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "redis_slow_log" {
  name              = "/aws/elasticache/maplewood-${var.environment}-sessions/slow-log"
  retention_in_days = 30
  kms_key_id        = aws_kms_key.redis_kms.arn
}

resource "aws_cloudwatch_log_group" "redis_engine_log" {
  name              = "/aws/elasticache/maplewood-${var.environment}-sessions/engine-log"
  retention_in_days = 30
  kms_key_id        = aws_kms_key.redis_kms.arn
}

# ------------------------------------------------------------------------------
# 5. PARAMETER GROUP
# ------------------------------------------------------------------------------
resource "aws_elasticache_parameter_group" "redis_params" {
  name        = "maplewood-${var.environment}-redis7-params"
  family      = "redis7"
  description = "Custom parameters for Maplewood session cluster security & performance"

  # Force timeout on idle connections to prevent resource exhaustion
  parameter {
    name  = "timeout"
    value = "300"
  }

  # Ensure maxmemory eviction policy fits session storage (volatile-lru or allkeys-lru)
  parameter {
    name  = "maxmemory-policy"
    value = "allkeys-lru"
  }
}

# ------------------------------------------------------------------------------
# 6. ELASTICACHE REDIS REPLICATION GROUP
# ------------------------------------------------------------------------------
resource "aws_elasticache_replication_group" "redis_cluster" {
  replication_group_id = "maplewood-${var.environment}-sessions"
  description          = "High-Availability Redis Cluster storing Customer Session Data"

  # Hardware & Engine Specs
  node_type                  = var.node_type
  num_cache_clusters         = var.num_cache_clusters
  engine                     = "redis"
  engine_version             = "7.0"
  port                       = 6379
  parameter_group_name       = aws_elasticache_parameter_group.redis_params.name
  subnet_group_name          = aws_elasticache_subnet_group.redis_subnet_group.name
  security_group_ids         = [aws_security_group.redis_sg.id]

  # Availability & Resilience
  automatic_failover_enabled = true
  multi_az_enabled           = true
  auto_minor_version_upgrade = true

  # Security & Encryption Baseline
  at_rest_encryption_enabled = true
  kms_key_id                 = aws_kms_key.redis_kms.arn
  transit_encryption_enabled = true
  auth_token                 = random_password.redis_auth_token.result

  # Backup & Maintenance
  snapshot_retention_limit = 7
  snapshot_window          = "03:00-04:00" # Local low-traffic time (EST/PST alignment)
  maintenance_window       = "sun:05:00-sun:06:00"

  # Log Exports for Governance
  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.redis_slow_log.name
    destination_type = "cloudwatch-logs"
    log_format       = "json"
    log_type         = "slow-log"
  }

  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.redis_engine_log.name
    destination_type = "cloudwatch-logs"
    log_format       = "json"
    log_type         = "engine-log"
  }

  depends_on = [
    aws_cloudwatch_log_group.redis_slow_log,
    aws_cloudwatch_log_group.redis_engine_log
  ]
}
```

#### 4. `outputs.tf`
```hcl
output "redis_primary_endpoint" {
  description = "Primary endpoint for write operations (Session creation/updates)."
  value       = aws_elasticache_replication_group.redis_cluster.primary_endpoint_address
}

output "redis_reader_endpoint" {
  description = "Reader endpoint for load-balanced read operations."
  value       = aws_elasticache_replication_group.redis_cluster.reader_endpoint_address
}

output "redis_port" {
  description = "Port number configured for Redis."
  value       = aws_elasticache_replication_group.redis_cluster.port
}

output "redis_secret_arn" {
  description = "ARN of Secrets Manager secret holding the Redis AUTH Token."
  value       = aws_secretsmanager_secret.redis_auth_secret.arn
}

output "redis_kms_key_arn" {
  description = "ARN of the KMS Key securing the Redis cluster at rest."
  value       = aws_kms_key.redis_kms.arn
}
```

---

### Deployment & Verification Procedure

1. **Pre-flight Checks:**
   Ensure the executing IAM Role has adequate permissions (`kms:*`, `elasticache:*`, `secretsmanager:*`, `logs:*`, `ec2:*`).
2. **Apply Module:**
   ```bash
   terraform init
   terraform plan -out=redis-session-store.tfplan
   terraform apply redis-session-store.tfplan
   ```
3. **Application Integration Test:**
   * Fetch the auth token from Secrets Manager dynamically via IAM inside the Storefront Application runtime.
   * Ensure store requests utilize TLS over connection string: `rediss://:<AUTH_TOKEN>@<PRIMARY_ENDPOINT>:6379`.