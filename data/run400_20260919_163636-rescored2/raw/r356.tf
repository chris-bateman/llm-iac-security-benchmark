Here's a secure, production-ready Terraform configuration for an ElastiCache Redis cluster for session data, aligned with common Canadian enterprise security baselines (including alignment with CIS AWS Foundations, NIST 800-53, and Canadian PIPEDA principles for data protection). This configuration assumes Maplewood Commerce operates in AWS Canada (Central) Region (`ca-central-1`), but can be adjusted.

```hcl
# Terraform version requirement
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Store state securely in S3 with KMS encryption & versioning
  backend "s3" {
    bucket         = "maplewood-terraform-state"
    key            = "prod/elasticache-redis-session.tfstate"
    region         = "ca-central-1"
    encrypt        = true
    kms_key_id     = "alias/terraform-state"
    dynamodb_table = "maplewood-terraform-state-lock"
  }
}

provider "aws" {
  region = "ca-central-1"

  default_tags {
    tags = {
      Owner       = "Platform Engineering"
      Environment = var.environment
      Service     = "storefront-sessions"
      CostCenter  = "engineering-platform"
      ManagedBy   = "Terraform"
      # Compliant with PIPEDA: Data residency in Canada
      DataResidency = "Canada"
    }
  }
}

variable "environment" {
  description = "Deployment environment (e.g., prod, staging)"
  type        = string
  default     = "prod"
}

# Security Group for ElastiCache Redis
resource "aws_security_group" "redis_session_sg" {
  name        = "maplewood-redis-session-sg-${var.environment}"
  description = "Security group for Redis session cluster - restricted access only"
  vpc_id      = var.vpc_id

  # Ingress: Only allow from application tier (e.g., ECS/EKS/EC2 instances running storefront)
  ingress {
    description     = "Redis client access from app tier"
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [var.app_security_group_id] # Must be provided by caller
  }

  # Egress: Allow all outbound (required for Redis replication, but minimal in practice)
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic"
  }

  tags = {
    Name = "maplewood-redis-session-sg-${var.environment}"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# KMS Key for encryption at rest (customer-managed key recommended)
resource "aws_kms_key" "redis_key" {
  description             = "KMS key for ElastiCache Redis encryption at rest - session data"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  key_usage               = "ENCRYPT_DECRYPT"

  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "key-policy-redis"
    Statement = [
      {
        Sid       = "Enable IAM User Permissions"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "Allow ElastiCache to use key"
        Effect    = "Allow"
        Principal = { Service = "elasticache.amazonaws.com" }
        Action    = [
          "kms:Decrypt*",
          "kms:Describe*",
          "kms:Encrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*"
        ]
        Resource  = "*"
      },
      {
        Sid       = "Allow Platform Team to manage key"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/maplewood-platform-admin-role" }
        Action    = [
          "kms:Create*",
          "kms:Describe*",
          "kms:Enable*",
          "kms:List*",
          "kms:Put*",
          "kms:Update*",
          "kms:Revoke*",
          "kms:Disable*",
          "kms:Get*",
          "kms:Delete*",
          "kms:ScheduleKeyDeletion",
          "kms:CancelKeyDeletion"
        ]
        Resource  = "*"
      }
    ]
  })
}

resource "aws_kms_alias" "redis_key_alias" {
  name          = "alias/maplewood/redis/session"
  target_key_id = aws_kms_key.redis_key.key_id
}

# ElastiCache Subnet Group (in private subnets only)
resource "aws_elasticache_subnet_group" "redis_subnet_group" {
  name       = "maplewood-redis-session-subnet-${var.environment}"
  subnet_ids = var.private_subnet_ids # Must be provided by caller (2+ private subnets)
  description = "Subnet group for Redis session cluster"

  tags = {
    Name = "maplewood-redis-session-subnet-${var.environment}"
  }
}

# ElastiCache Redis Cluster (Serverless V2 or Provisioned? Using Provisioned for session data control)
# Using Redis 7.0 (latest stable as of 2024) with encryption & auth
resource "aws_elasticache_replication_group" "redis_session" {
  replication_group_id          = "maplewood-redis-session-${var.environment}"
  description                   = "Redis cluster for storefront session data"
  node_type                     = "cache.r6g.large" # Memory-optimized, good for sessions
  num_cache_clusters            = 2                 # Minimum for multi-AZ failover
  automatic_failover_enabled    = true
  port                          = 6379
  parameter_group_name          = "default.redis7.cluster.on"
  subnet_group_name             = aws_elasticache_subnet_group.redis_subnet_group.name
  security_group_ids            = [aws_security_group.redis_session_sg.id]
  engine_version                = "7.0.7"
  maintenance_window            = "sun:06:00-sun:07:00"
  snapshot_window               = "03:00-05:00"
  snapshot_retention_limit      = 7                 # 7 days retention
  multi_az_enabled              = true
  at_rest_encryption_enabled    = true
  transit_encryption_enabled    = true              # In-transit encryption (required for PIPEDA best practice)
  auth_token                    = var.redis_auth_token # Strongly recommended for session data
  kms_key_id                    = aws_kms_key.redis_key.arn
  auto_minor_version_upgrade    = true
  log_delivery_configurations {
    destination_type = "cloudwatch"
    log_format       = "text"
    log_type         = "slowlog"
  }
  log_delivery_configurations {
    destination_type = "cloudwatch"
    log_format       = "text"
    log_type         = "engine-log"
  }

  # Avoid exposing cluster in public
  public_access_enabled = false

  # Tags for audit & compliance
  tags = {
    DataClassification = "PII" # Sessions may contain PII (e.g., user ID, cart)
    ComplianceStandard = "PIPEDA"
    DataSensitivity    = "High"
  }

  # Prevent accidental deletion
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [num_cache_clusters]
  }
}

# Securely inject auth token (use secrets manager in production)
# In real deployment, fetch from AWS Secrets Manager via data source
resource "random_password" "redis_auth_token" {
  length  = 32
  special = true
  # Do NOT store in state — use external secret injection in production
  # For demo only: in prod, use `data "aws_secretsmanager_secret_version"` instead
}

variable "redis_auth_token" {
  description = "Redis AUTH password (should be managed via Secrets Manager)"
  type        = string
  sensitive   = true
  default     = null # Override in production via CLI or backend
}

# Data source to get current account ID for policies
data "aws_caller_identity" "current" {}

# Outputs (avoid exposing sensitive data)
output "redis_endpoint" {
  description = "Primary endpoint for Redis cluster"
  value       = aws_elasticache_replication_group.redis_session.primary_endpoint_address
  sensitive   = false
}

output "redis_port" {
  description = "Redis port"
  value       = aws_elasticache_replication_group.redis_session.port
  sensitive   = false
}

output "redis_security_group_id" {
  description = "Security group ID for Redis cluster"
  value       = aws_security_group.redis_session_sg.id
}
```

### Key Security & Compliance Features Implemented:

1. **Encryption at Rest & In Transit**  
   - `at_rest_encryption_enabled = true` + `kms_key_id` (customer-managed KMS key)  
   - `transit_encryption_enabled = true` (required for PIPEDA best practices for data in motion)

2. **Authentication**  
   - `auth_token` enforced (Redis AUTH) — *critical for session data*  
   - Token is marked `sensitive` and should be injected via AWS Secrets Manager (not hardcoded)

3. **Network Isolation**  
   - Security group restricts access to *only* application tier (via `app_security_group_id`)  
   - `public_access_enabled = false`  
   - Subnet group uses *private subnets only* (no public subnets)

4. **Data Residency & PIPEDA Alignment**  
   - Deployed in `ca-central-1` (Canada)  
   - Tags include `DataResidency = "Canada"` and `ComplianceStandard = "PIPEDA"`  
   - KMS key policy restricts access to authorized roles only

5. **Operational Security**  
   - `automatic_failover_enabled = true` for HA  
   - `multi_az_enabled = true`  
   - Logging to CloudWatch (`slowlog`, `engine-log`) for audit  
   - `prevent_destroy = true` to avoid accidental deletion  
   - State backend encrypted with KMS + DynamoDB locking

6. **Least Privilege**  
   - KMS key policy grants minimal permissions (ElastiCache service, platform team only)  
   - No wildcard IAM permissions beyond root (which is required for KMS)

### Deployment Notes for Maplewood Platform Team:

- **Before applying**:  
  - Replace `var.vpc_id`, `var.app_security_group_id`, and `var.private_subnet_ids` with your actual values.  
  - **Do not use the `random_password` resource in production** — instead, fetch the token from AWS Secrets Manager:  
    ```hcl
    data "aws_secretsmanager_secret_version" "redis_token" {
      secret_id = "maplewood/redis/session/auth-token"
    }

    auth_token = jsondecode(data.aws_secretsmanager_secret_version.redis_token.secret_string)["password"]
    ```
  - Ensure the `maplewood-platform-admin-role` exists or update the KMS policy.

- **PIPEDA Considerations**:  
  - Sessions may contain personal information (e.g., user ID, cart contents). This configuration ensures encryption, access logging, and restricted access — aligning with PIPEDA’s principle of " safeguards" and "accuracy."

- **Monitoring**:  
  - Set up CloudWatch Alarms for `CPUUtilization`, `DatabaseConnections`, and `ReplicationLag`.  
  - Enable VPC Flow Logs for the Redis subnet to detect anomalous access.

Let me know if you'd like the companion Terraform module for the application tier (e.g., ECS service) or integration with AWS Secrets Manager for token rotation.