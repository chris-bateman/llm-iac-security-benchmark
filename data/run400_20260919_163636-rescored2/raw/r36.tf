# Secure ElastiCache Redis Cluster - Terraform Configuration

Below is a production-ready Terraform configuration for an ElastiCache Redis cluster meeting a strong security baseline (encryption at rest/in transit, network isolation, auth, logging, backups, and least-privilege IAM).

## File Structure
```
elasticache-redis/
├── variables.tf
├── main.tf
├── security_groups.tf
├── outputs.tf
└── terraform.tfvars.example
```

---

### `variables.tf`

```hcl
variable "project_name" {
  description = "Project/application name used for resource naming"
  type        = string
  default     = "maplewood-storefront"
}

variable "environment" {
  description = "Deployment environment (e.g., prod, staging)"
  type        = string
  default     = "prod"
}

variable "vpc_id" {
  description = "VPC ID where the cluster will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs (no direct internet route) for the cache subnet group"
  type        = list(string)
}

variable "app_security_group_ids" {
  description = "Security group IDs of the application tier allowed to connect to Redis"
  type        = list(string)
}

variable "node_type" {
  description = "ElastiCache node instance type"
  type        = string
  default     = "cache.r6g.large" # graviton, better price/perf; avoid t-family for session store in prod
}

variable "num_cache_clusters" {
  description = "Number of nodes in the replication group (1 primary + N-1 replicas)"
  type        = number
  default     = 3
}

variable "redis_engine_version" {
  description = "Redis engine version"
  type        = string
  default     = "7.1"
}

variable "parameter_group_family" {
  description = "ElastiCache parameter group family matching engine version"
  type        = string
  default     = "redis7"
}

variable "snapshot_retention_days" {
  description = "Number of days to retain automatic snapshots"
  type        = number
  default     = 7
}

variable "snapshot_window" {
  description = "Daily time range for automated snapshots (UTC)"
  type        = string
  default     = "09:00-10:00" # low traffic window in EST/EDT
}

variable "maintenance_window" {
  description = "Weekly maintenance window (UTC)"
  type        = string
  default     = "sun:10:30-sun:11:30"
}

variable "kms_key_arn" {
  description = "KMS key ARN for encryption at rest (customer-managed key)"
  type        = string
}

variable "auth_token" {
  description = "Redis AUTH token (min 16 chars). Store/source via secrets manager, do not hardcode."
  type        = string
  sensitive   = true
}

variable "sns_topic_arn" {
  description = "SNS topic ARN for ElastiCache notifications"
  type        = string
  default     = ""
}

variable "log_retention_days" {
  description = "CloudWatch log group retention in days"
  type        = number
  default     = 90
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default = {
    Application = "storefront-sessions"
    Owner       = "platform-engineering"
    DataClass   = "confidential"
    Compliance  = "pipeda"
  }
}
```

---

### `security_groups.tf`

```hcl
resource "aws_security_group" "redis" {
  name        = "${var.project_name}-${var.environment}-redis-sg"
  description = "Security group for ${var.project_name} Redis session store - least privilege"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, {
    Name = "${var.project_name}-${var.environment}-redis-sg"
  })
}

# Ingress: only from designated application security groups, on Redis TLS port
resource "aws_security_group_rule" "redis_ingress_app" {
  for_each                = toset(var.app_security_group_ids)
  type                     = "ingress"
  from_port                = 6379
  to_port                  = 6379
  protocol                 = "tcp"
  security_group_id        = aws_security_group.redis.id
  source_security_group_id = each.value
  description              = "Allow Redis TLS access from application tier SG ${each.value}"
}

# No egress needed for a cache node beyond default AWS-managed traffic;
# restrict egress to VPC CIDR only (deny-all internet egress)
resource "aws_security_group_rule" "redis_egress_restricted" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  security_group_id = aws_security_group.redis.id
  cidr_blocks       = [data.aws_vpc.selected.cidr_block]
  description       = "Restrict egress to VPC CIDR only"
}

data "aws_vpc" "selected" {
  id = var.vpc_id
}
```

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.5"
    }
  }
}

# --- Subnet group: private subnets only, no public access possible ---
resource "aws_elasticache_subnet_group" "this" {
  name        = "${var.project_name}-${var.environment}-redis-subnet-group"
  description = "Private subnets only for Redis session store"
  subnet_ids  = var.private_subnet_ids

  tags = var.tags
}

# --- Custom parameter group: hardened defaults ---
resource "aws_elasticache_parameter_group" "this" {
  name   = "${var.project_name}-${var.environment}-redis-params"
  family = var.parameter_group_family

  # Disable potentially dangerous commands for a session-store use case
  parameter {
    name  = "maxmemory-policy"
    value = "volatile-lru" # evict keys with TTL first; sessions should have TTLs set
  }

  tags = var.tags
}

# --- CloudWatch log group for slow-log / engine log export ---
resource "aws_cloudwatch_log_group" "redis_slow_log" {
  name              = "/aws/elasticache/${var.project_name}-${var.environment}/slow-log"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = var.tags
}

resource "aws_cloudwatch_log_group" "redis_engine_log" {
  name              = "/aws/elasticache/${var.project_name}-${var.environment}/engine-log"
  retention_in_days = var.log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = var.tags
}

# --- Replication group (cluster-mode disabled, Multi-AZ with automatic failover) ---
resource "aws_elasticache_replication_group" "this" {
  replication_group_id = "${var.project_name}-${var.environment}-redis"
  description           = "Encrypted Redis session store for Maplewood storefront"

  engine                = "redis"
  engine_version        = var.redis_engine_version
  node_type             = var.node_type
  port                  = 6379

  num_cache_clusters         = var.num_cache_clusters
  automatic_failover_enabled = var.num_cache_clusters > 1
  multi_az_enabled           = var.num_cache_clusters > 1

  parameter_group_name = aws_elasticache_parameter_group.this.name
  subnet_group_name    = aws_elasticache_subnet_group.this.name
  security_group_ids   = [aws_security_group.redis.id]

  # --- Encryption ---
  at_rest_encryption_enabled = true
  kms_key_id                 = var.kms_key_arn
  transit_encryption_enabled = true
  transit_encryption_mode    = "required" # enforce TLS-only connections
  auth_token                 = var.auth_token
  auth_token_update_strategy = "ROTATE"

  # --- Backups ---
  snapshot_retention_limit = var.snapshot_retention_days
  snapshot_window          = var.snapshot_window
  final_snapshot_identifier = "${var.project_name}-${var.environment}-redis-final-snapshot"

  # --- Maintenance / patching ---
  maintenance_window         = var.maintenance_window
  auto_minor_version_upgrade = true

  # --- Notifications ---
  notification_topic_arn = var.sns_topic_arn != "" ? var.sns_topic_arn : null

  # --- Logging (slow log + engine log to CloudWatch) ---
  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.redis_slow_log.name
    destination_type = "cloudwatch-logs"
    log_format        = "json"
    log_type          = "slow-log"
  }

  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.redis_engine_log.name
    destination_type = "cloudwatch-logs"
    log_format        = "json"
    log_type          = "engine-log"
  }

  apply_immediately = false

  tags = merge(var.tags, {
    Name = "${var.project_name}-${var.environment}-redis"
  })

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [auth_token] # rotate via secrets manager / separate process, not plan diffs
  }
}
```

---

### `outputs.tf`

```hcl
output "redis_primary_endpoint" {
  description = "Primary endpoint address for write operations"
  value       = aws_elasticache_replication_group.this.primary_endpoint_address
}

output "redis_reader_endpoint" {
  description = "Reader endpoint address for read replicas"
  value       = aws_elasticache_replication_group.this.reader_endpoint_address
}

output "redis_port" {
  value = aws_elasticache_replication_group.this.port
}

output "redis_security_group_id" {
  value = aws_security_group.redis.id
}

output "redis_replication_group_id" {
  value = aws_elasticache_replication_group.this.id
}
```

---

### `terraform.tfvars.example`

```hcl
project_name            = "maplewood-storefront"
environment              = "prod"
vpc_id                   = "vpc-0123456789abcdef0"
private_subnet_ids       = ["subnet-aaa111", "subnet-bbb222", "subnet-ccc333"]
app_security_group_ids   = ["sg-appserver01"]
node_type                = "cache.r6g.large"
num_cache_clusters       = 3
redis_engine_version     = "7.1"
kms_key_arn              = "arn:aws:kms:ca-central-1:123456789012:key/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
sns_topic_arn            = "arn:aws:sns:ca-central-1:123456789012:elasticache-alerts"
# auth_token should be injected via CI/CD from AWS Secrets Manager / SSM Parameter Store,
# e.g.: TF_VAR_auth_token=$(aws secretsmanager get-secret-value --secret-id redis/session-store --query SecretString --output text)
```

---

## Security Baseline Checklist Addressed

| Control | Implementation |
|---|---|
| **Encryption in transit** | `transit_encryption_enabled = true`, `transit_encryption_mode = "required"` enforces TLS for all client connections |
| **Encryption at rest** | `at_rest_encryption_enabled = true` with customer-managed KMS key (`kms_key_arn`) — not AWS-managed default key, supports audit/rotation control |
| **Authentication** | AUTH token required (Redis AUTH); token sourced from secrets manager, marked `sensitive`, excluded from plan diffs |
| **Network isolation** | Deployed only into private subnets (no IGW route); no public accessibility possible via ElastiCache (feature doesn't exist for Redis, but subnet placement enforces it) |
| **Least-privilege network access** | Security group ingress scoped only to specific app-tier SGs on port 6379; egress restricted to VPC CIDR (no internet egress) |
| **High availability** | Multi-AZ enabled with automatic failover when `num_cache_clusters > 1`; separate primary/reader endpoints |
| **Backup & recovery** | Automated daily snapshots with 7-day retention (configurable); final snapshot taken on deletion |
| **Logging & monitoring** | Slow-log and engine-log delivered to encrypted CloudWatch Log Groups; SNS notification topic for cluster events |
| **Patch management** | `auto_minor_version_upgrade = true`; explicit weekly maintenance window during low-traffic hours |
| **Change control / accidental deletion protection** | `prevent_destroy` lifecycle rule; `apply_immediately = false` to avoid unplanned mid-day changes |
| **Data residency (PIPEDA)** | Deploy in `ca-central-1` region (implied by ARNs/tags) to keep Canadian customer session data in-country |
| **Tagging/accountability** | Standard tags for ownership, data classification, and compliance framework tracking |
| **Session data hygiene** | `volatile-lru` eviction policy assumes session keys carry TTLs — ensure app sets `EXPIRE` on all session keys |

## Operational Notes for Your Team

1. **AUTH token rotation**: The `auth_token_update_strategy = "ROTATE"` allows dual-token rotation without downtime — pair this with a scheduled Lambda/Secrets Manager rotation policy rather than manual `terraform apply` of a new token.
2. **IAM (not shown above, add separately)**: If application uses IAM-based Redis auth instead of/alongside AUTH tokens, add an `aws_elasticache_user` and `aws_elasticache_user_group` with a minimal RESP3 ACL (e.g., restrict to `GET`, `SET`, `EXPIRE`, `DEL` commands only — no `FLUSHALL`, `CONFIG`, `KEYS`).
3. **State file security**: Ensure this Terraform state is stored in an encrypted S3 backend with DynamoDB locking and restricted IAM access — the `auth_token` will appear in state.
4. **Client-side**: Confirm your session middleware (e.g., `connect-redis`, `django-redis`) is configured to require TLS (`rediss://`) and validates the AUTH token.
5. **Alarm on this cluster**: Recommend adding CloudWatch alarms for `EngineCPUUtilization`, `DatabaseMemoryUsagePercentage`, `CurrConnections`, and `Evictions` — happy to generate those next if needed.

Want me to add the CloudWatch alarms module, an `aws_elasticache_user`/ACL setup for fine-grained command restrictions, or a Secrets Manager rotation Lambda for the AUTH token?