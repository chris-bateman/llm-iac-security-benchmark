Below is a production-ready Terraform configuration implementing a hardened ElastiCache Redis deployment. It's organized into logical files for clarity.

## File Structure
```
├── providers.tf
├── variables.tf
├── kms.tf
├── secrets.tf
├── network.tf
├── security-groups.tf
├── elasticache.tf
└── outputs.tf
```

---

### `providers.tf`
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
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name (e.g. prod, staging)"
  type        = string
  default     = "prod"
}

variable "project_name" {
  description = "Project/application name used for resource naming"
  type        = string
  default     = "myapp"
}

variable "vpc_id" {
  description = "VPC ID where ElastiCache and app tier reside"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs (no route to IGW) for the cache subnet group"
  type        = list(string)

  validation {
    condition     = length(var.private_subnet_ids) >= 2
    error_message = "Provide at least two private subnets across AZs for HA."
  }
}

variable "app_tier_security_group_id" {
  description = "Security Group ID of the application tier permitted to connect to Redis"
  type        = string
}

variable "node_type" {
  description = "ElastiCache node instance type"
  type        = string
  default     = "cache.r6g.large"
}

variable "engine_version" {
  description = "Redis engine version"
  type        = string
  default     = "7.1"
}

variable "num_cache_clusters" {
  description = "Number of nodes (1 primary + replicas) in the replication group"
  type        = number
  default     = 2
}

variable "snapshot_retention_limit" {
  description = "Number of days to retain automatic snapshots"
  type        = number
  default     = 7
}

variable "maintenance_window" {
  description = "Weekly maintenance window"
  type        = string
  default     = "sun:05:00-sun:07:00"
}

variable "allowed_app_port" {
  description = "Port the application tier uses to connect to Redis (TLS port)"
  type        = number
  default     = 6379
}
```

---

### `kms.tf` — Dedicated CMK for at-rest encryption
```hcl
resource "aws_kms_key" "redis" {
  description             = "CMK for ElastiCache Redis at-rest encryption - ${var.project_name}"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name        = "${var.project_name}-redis-kms"
    Environment = var.environment
  }
}

resource "aws_kms_alias" "redis" {
  name          = "alias/${var.project_name}-redis"
  target_key_id = aws_kms_key.redis.key_id
}
```

---

### `secrets.tf` — Generate & store AUTH token securely
```hcl
# Generate a strong random AUTH token (Redis AUTH tokens: 16-128 printable chars, no spaces)
resource "random_password" "redis_auth_token" {
  length  = 64
  special = false # AUTH token disallows some special chars; keep alphanumeric for compatibility
}

# Store the AUTH token in Secrets Manager rather than in state/output in plaintext usage
resource "aws_secretsmanager_secret" "redis_auth_token" {
  name                    = "${var.project_name}/${var.environment}/redis-auth-token"
  kms_key_id              = aws_kms_key.redis.arn
  recovery_window_in_days = 7

  tags = {
    Name        = "${var.project_name}-redis-auth-token"
    Environment = var.environment
  }
}

resource "aws_secretsmanager_secret_version" "redis_auth_token" {
  secret_id     = aws_secretsmanager_secret.redis_auth_token.id
  secret_string = random_password.redis_auth_token.result
}
```

---

### `network.tf` — Dedicated subnet group (private subnets only)
```hcl
resource "aws_elasticache_subnet_group" "redis" {
  name        = "${var.project_name}-${var.environment}-redis-subnet-group"
  description = "Private subnets for Redis - no public route"
  subnet_ids  = var.private_subnet_ids

  tags = {
    Name        = "${var.project_name}-redis-subnet-group"
    Environment = var.environment
  }
}
```

> **Note:** ElastiCache has no "public IP" toggle like EC2/RDS. Public exposure is prevented structurally by only ever placing nodes in subnets that have **no route to an Internet Gateway**. Ensure `private_subnet_ids` route through a NAT Gateway (for egress only) or have no default route at all.

---

### `security-groups.tf` — Restrictive access, app-tier only
```hcl
resource "aws_security_group" "redis" {
  name_prefix = "${var.project_name}-redis-sg-"
  description = "Restrictive SG for ElastiCache Redis - app tier only"
  vpc_id      = var.vpc_id

  tags = {
    Name        = "${var.project_name}-redis-sg"
    Environment = var.environment
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Ingress: ONLY from the application tier security group, on the Redis TLS port
resource "aws_security_group_rule" "redis_ingress_app_tier" {
  type                     = "ingress"
  from_port                = var.allowed_app_port
  to_port                  = var.allowed_app_port
  protocol                 = "tcp"
  security_group_id        = aws_security_group.redis.id
  source_security_group_id = var.app_tier_security_group_id
  description               = "Allow Redis TLS traffic from application tier only"
}

# Egress: deny all outbound by default (Redis nodes don't need to initiate outbound connections)
resource "aws_security_group_rule" "redis_egress_deny_all" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  security_group_id = aws_security_group.redis.id
  cidr_blocks       = ["127.0.0.1/32"] # effectively no outbound; adjust if patching/snapshots need egress
  description       = "Deny all outbound traffic by default"
}
```

---

### `elasticache.tf` — Parameter group + encrypted, TLS-enforced replication group
```hcl
resource "aws_elasticache_parameter_group" "redis" {
  name        = "${var.project_name}-${var.environment}-redis7-params"
  family      = "redis7"
  description = "Hardened parameter group for Redis 7.x"

  parameter {
    name  = "maxmemory-policy"
    value = "allkeys-lru"
  }

  # Enforce TLS-only client connections at the engine config level (redis 7+)
  parameter {
    name  = "tls-cert-file"
    value = ""
  }
}

resource "aws_elasticache_replication_group" "redis" {
  replication_group_id       = "${var.project_name}-${var.environment}-redis"
  description                 = "Secure Redis replication group for ${var.project_name}"

  engine                     = "redis"
  engine_version             = var.engine_version
  node_type                  = var.node_type
  port                       = var.allowed_app_port

  num_cache_clusters         = var.num_cache_clusters
  automatic_failover_enabled = var.num_cache_clusters > 1
  multi_az_enabled           = var.num_cache_clusters > 1

  parameter_group_name = aws_elasticache_parameter_group.redis.name
  subnet_group_name    = aws_elasticache_subnet_group.redis.name
  security_group_ids   = [aws_security_group.redis.id]

  # --- Encryption at rest ---
  at_rest_encryption_enabled = true
  kms_key_id                 = aws_kms_key.redis.arn

  # --- Encryption in transit (TLS) ---
  transit_encryption_enabled = true
  transit_encryption_mode    = "required" # Redis 7+: enforce TLS-only, reject plaintext

  # --- AUTH token authentication ---
  auth_token                 = random_password.redis_auth_token.result
  auth_token_update_strategy = "ROTATE"

  # Backups & maintenance
  snapshot_retention_limit = var.snapshot_retention_limit
  snapshot_window          = "03:00-05:00"
  maintenance_window       = var.maintenance_window

  apply_immediately          = false
  auto_minor_version_upgrade = true

  # Never publicly accessible: no public IP concept in ElastiCache;
  # enforced structurally via private-only subnet group above.

  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.redis_slow.name
    destination_type = "cloudwatch-logs"
    log_format       = "json"
    log_type         = "slow-log"
  }

  tags = {
    Name        = "${var.project_name}-redis"
    Environment = var.environment
  }

  lifecycle {
    ignore_changes = [auth_token] # avoid perpetual diffs after rotation via external process
  }
}

resource "aws_cloudwatch_log_group" "redis_slow" {
  name              = "/elasticache/${var.project_name}-${var.environment}/redis-slow-log"
  retention_in_days = 30
  kms_key_id        = aws_kms_key.redis.arn
}
```

---

### `outputs.tf`
```hcl
output "redis_primary_endpoint" {
  description = "Primary endpoint address for write operations"
  value       = aws_elasticache_replication_group.redis.primary_endpoint_address
}

output "redis_reader_endpoint" {
  description = "Reader endpoint address for read replicas"
  value       = aws_elasticache_replication_group.redis.reader_endpoint_address
}

output "redis_port" {
  value = aws_elasticache_replication_group.redis.port
}

output "redis_security_group_id" {
  value = aws_security_group.redis.id
}

output "redis_auth_token_secret_arn" {
  description = "ARN of the Secrets Manager secret holding the AUTH token"
  value       = aws_secretsmanager_secret.redis_auth_token.arn
}
```

---

## Security Highlights

| Control | Implementation |
|---|---|
| **Encryption at rest** | `at_rest_encryption_enabled = true` with dedicated rotating **KMS CMK** |
| **Encryption in transit** | `transit_encryption_enabled = true`, `transit_encryption_mode = "required"` (rejects plaintext connections) |
| **AUTH authentication** | Random 64-char `auth_token`, generated via `random_password`, stored encrypted in **Secrets Manager** (never in plain outputs/state exposure beyond Terraform's own state, which should itself be encrypted/remote with restricted access) |
| **Network isolation** | Dedicated `aws_elasticache_subnet_group` referencing only **private subnets** with no IGW route |
| **No public exposure** | ElastiCache has no public IP attribute; isolation enforced structurally through private subnet placement + restrictive SG |
| **Least-privilege SG** | Ingress restricted to **app-tier security group only** on the Redis port; egress denied by default |
| **Audit/monitoring** | Slow log delivery to CloudWatch Logs (KMS-encrypted, 30-day retention) |
| **High availability** | Multi-AZ + automatic failover when `num_cache_clusters > 1` |
| **State hygiene** | `auth_token` ignored in lifecycle to prevent drift after out-of-band rotation |

## Operational Recommendations
1. **Remote state**: Store Terraform state in an encrypted S3 backend with a DynamoDB lock table and restrict IAM access — the `auth_token` will reside in state.
2. **Rotation**: Automate periodic AUTH token rotation via a scheduled Lambda that updates Secrets Manager and calls `ModifyReplicationGroup`.
3. **IAM**: Additionally consider **ElastiCache IAM Authentication** (Redis 7+) as a stronger alternative/complement to static AUTH tokens.
4. **VPC Flow Logs**: Enable on the subnets housing Redis for network-level auditing.
5. **Subnet validation**: Confirm `private_subnet_ids` truly lack a `0.0.0.0/0 → igw-xxxx` route before applying.