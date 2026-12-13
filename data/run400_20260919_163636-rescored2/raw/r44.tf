# Secure RDS Configuration with Terraform

This configuration provisions a hardened, production-grade RDS PostgreSQL instance following AWS security best practices: private networking, CMK encryption with rotation, enforced TLS, Multi-AZ, Performance Insights, Enhanced Monitoring, and automated backups with PITR.

## File Structure
```
.
├── variables.tf
├── kms.tf
├── security_group.tf
├── monitoring.tf
├── rds.tf
├── outputs.tf
└── versions.tf
```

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
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project/name prefix for resource tagging"
  type        = string
  default     = "secure-app"
}

variable "environment" {
  description = "Deployment environment (e.g. prod, staging)"
  type        = string
  default     = "prod"
}

variable "vpc_id" {
  description = "VPC ID where RDS will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group (must NOT have route to IGW)"
  type        = list(string)

  validation {
    condition     = length(var.private_subnet_ids) >= 2
    error_message = "Provide at least two private subnets across different AZs for Multi-AZ support."
  }
}

variable "app_security_group_ids" {
  description = "Security group IDs of application/bastion tier permitted to reach the DB on 5432"
  type        = list(string)
}

variable "db_name" {
  description = "Initial database name"
  type        = string
  default     = "appdb"
}

variable "master_username" {
  description = "Master username for the DB instance (avoid 'admin'/'root')"
  type        = string
  default     = "db_owner"
}

variable "engine_version" {
  description = "PostgreSQL engine version"
  type        = string
  default     = "16.3"
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.r6g.large"
}

variable "allocated_storage" {
  description = "Initial allocated storage in GB"
  type        = number
  default     = 100
}

variable "max_allocated_storage" {
  description = "Max storage for autoscaling (GB)"
  type        = number
  default     = 500
}

variable "backup_retention_period" {
  description = "Number of days to retain automated backups (enables PITR)"
  type        = number
  default     = 30
}

variable "kms_key_rotation_days" {
  description = "Rotation period in days for the customer-managed KMS key (AWS default rotation is annual; use a key policy + Lambda for custom schedules if <365 days required)"
  type        = number
  default     = 90
}

variable "sns_alarm_topic_arn" {
  description = "Optional SNS topic ARN for CloudWatch alarms"
  type        = string
  default     = ""
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
```

---

### `kms.tf`

```hcl
# Customer-managed KMS key dedicated to RDS storage & Performance Insights encryption
resource "aws_kms_key" "rds" {
  description             = "CMK for encrypting ${var.project}-${var.environment} RDS storage, backups, and Performance Insights"
  deletion_window_in_days = 30
  enable_key_rotation     = true # Enables automatic annual rotation managed by AWS KMS

  # Restrictive key policy: only root account admin + RDS service can use it
  policy = data.aws_iam_policy_document.kms_rds.json

  tags = merge(var.tags, {
    Name        = "${var.project}-${var.environment}-rds-kms"
    Environment = var.environment
  })
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.project}-${var.environment}-rds"
  target_key_id = aws_kms_key.rds.key_id
}

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "kms_rds" {
  statement {
    sid     = "EnableRootAccountFullAccess"
    effect  = "Allow"
    actions = ["kms:*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    resources = ["*"]
  }

  statement {
    sid    = "AllowRDSServiceUseOfKey"
    effect = "Allow"
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:CreateGrant",
      "kms:DescribeKey",
    ]
    principals {
      type        = "Service"
      identifiers = ["rds.amazonaws.com"]
    }
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

# NOTE:
# AWS KMS native rotation only supports a fixed ~365-day cycle for CMKs.
# To honor a *custom* rotation schedule (e.g. every 90 days per var.kms_key_rotation_days),
# pair this key with a scheduled Lambda (via EventBridge) that creates a new CMK,
# re-points the alias, and re-encrypts data keys, OR use AWS KMS's newer
# "rotate-on-demand" API through automation. Below is the EventBridge scaffold
# that fires a rotation Lambda on the desired schedule.

resource "aws_cloudwatch_event_rule" "kms_rotation_schedule" {
  name                = "${var.project}-${var.environment}-kms-rotation"
  description         = "Triggers custom KMS rotation workflow every ${var.kms_key_rotation_days} days"
  schedule_expression = "rate(${var.kms_key_rotation_days} days)"
}

# Target Lambda ARN should be supplied by a separate rotation-automation module
# resource "aws_cloudwatch_event_target" "kms_rotation_target" {
#   rule      = aws_cloudwatch_event_rule.kms_rotation_schedule.name
#   target_id = "kms-rotation-lambda"
#   arn       = aws_lambda_function.kms_rotation.arn
# }
```

---

### `security_group.tf`

```hcl
# Restrictive SG: only allows inbound Postgres traffic from explicitly named app SGs.
resource "aws_security_group" "rds" {
  name_prefix = "${var.project}-${var.environment}-rds-sg-"
  description = "Restrictive SG for RDS - allows TLS Postgres only from app tier"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-rds-sg"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "app_to_db" {
  for_each = toset(var.app_security_group_ids)

  security_group_id            = aws_security_group.rds.id
  referenced_security_group_id = each.value
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Postgres access from application tier SG ${each.value}"
}

# Egress locked down; DB does not need to initiate outbound connections
# beyond AWS service endpoints (monitoring, KMS). Adjust if using extensions
# that require outbound (e.g., S3 export).
resource "aws_vpc_security_group_egress_rule" "https_only" {
  security_group_id = aws_security_group.rds.id
  ip_protocol        = "tcp"
  from_port          = 443
  to_port             = 443
  cidr_ipv4          = "0.0.0.0/0"
  description        = "Allow HTTPS egress for AWS API calls (monitoring/KMS)"
}
```

---

### `monitoring.tf`

```hcl
# IAM role required for RDS Enhanced Monitoring
data "aws_iam_policy_document" "monitoring_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "rds_enhanced_monitoring" {
  name               = "${var.project}-${var.environment}-rds-monitoring-role"
  assume_role_policy = data.aws_iam_policy_document.monitoring_assume.json

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "rds_enhanced_monitoring" {
  role       = aws_iam_role.rds_enhanced_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# CloudWatch alarms for key security/health signals
resource "aws_cloudwatch_metric_alarm" "rds_cpu_high" {
  alarm_name          = "${var.project}-${var.environment}-rds-cpu-high"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "CPUUtilization"
  namespace           = "AWS/RDS"
  period              = 300
  statistic           = "Average"
  threshold           = 85
  alarm_description   = "RDS CPU utilization above 85%"
  dimensions = {
    DBInstanceIdentifier = aws_db_instance.this.id
  }
  alarm_actions = var.sns_alarm_topic_arn != "" ? [var.sns_alarm_topic_arn] : []
}

resource "aws_cloudwatch_metric_alarm" "rds_storage_low" {
  alarm_name          = "${var.project}-${var.environment}-rds-storage-low"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 1
  metric_name         = "FreeStorageSpace"
  namespace           = "AWS/RDS"
  period              = 300
  statistic           = "Average"
  threshold           = 10 * 1024 * 1024 * 1024 # 10 GB
  alarm_description   = "RDS free storage below 10GB"
  dimensions = {
    DBInstanceIdentifier = aws_db_instance.this.id
  }
  alarm_actions = var.sns_alarm_topic_arn != "" ? [var.sns_alarm_topic_arn] : []
}
```

---

### `rds.tf`

```hcl
resource "aws_db_subnet_group" "private" {
  name        = "${var.project}-${var.environment}-db-subnet-group"
  description = "Private subnets (no IGW route) for RDS"
  subnet_ids  = var.private_subnet_ids

  tags = merge(var.tags, {
    Name = "${var.project}-${var.environment}-db-subnet-group"
  })
}

# Parameter group enforcing SSL/TLS on all connections
resource "aws_db_parameter_group" "enforce_ssl" {
  name_prefix = "${var.project}-${var.environment}-pg16-"
  family      = "postgres16"
  description = "Enforces SSL and hardens defaults"

  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "immediate"
  }

  # Reduce log surface for sensitive data while keeping audit-relevant logs
  parameter {
    name         = "log_connections"
    value        = "1"
    apply_method = "immediate"
  }

  parameter {
    name         = "log_disconnections"
    value        = "1"
    apply_method = "immediate"
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = var.tags
}

resource "aws_db_instance" "this" {
  identifier     = "${var.project}-${var.environment}-db"
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  # --- Storage & Encryption ---
  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  # --- Identity / Auth ---
  db_name  = var.db_name
  username = var.master_username

  # Use RDS-native managed master password stored & rotated automatically
  # in AWS Secrets Manager, encrypted with the same CMK.
  manage_master_user_password = true
  master_user_secret_kms_key_id = aws_kms_key.rds.arn

  # --- Networking (Private, no public access) ---
  db_subnet_group_name   = aws_db_subnet_group.private.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  network_type           = "IPV4"

  # --- High Availability ---
  multi_az = true

  # --- Enforce SSL via parameter group ---
  parameter_group_name = aws_db_parameter_group.enforce_ssl.name

  # --- Backups & Point-in-Time Recovery ---
  backup_retention_period   = var.backup_retention_period # >0 enables PITR
  backup_window             = "03:00-04:00"
  maintenance_window        = "sun:04:30-sun:05:30"
  copy_tags_to_snapshot     = true
  delete_automated_backups  = false
  final_snapshot_identifier = "${var.project}-${var.environment}-final-snapshot"
  skip_final_snapshot       = false
  deletion_protection       = true

  # --- Observability ---
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.rds.arn
  performance_insights_retention_period = 731 # 2 years (long-term retention)

  monitoring_interval = 15 # seconds; enables Enhanced Monitoring
  monitoring_role_arn = aws_iam_role.rds_enhanced_monitoring.arn

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  # --- Patch & Change Management ---
  auto_minor_version_upgrade = true
  apply_immediately          = false # avoid unplanned prod disruption

  # --- CA certificate for TLS validation by clients ---
  ca_cert_identifier = "rds-ca-rsa2048-g1"

  tags = merge(var.tags, {
    Name        = "${var.project}-${var.environment}-db"
    Environment = var.environment
    Encrypted   = "true"
  })

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [master_user_secret_kms_key_id] # avoid drift on rotation
  }
}
```

---

### `outputs.tf`

```hcl
output "db_instance_endpoint" {
  description = "Connection endpoint (private, VPC-internal only)"
  value       = aws_db_instance.this.endpoint
  sensitive   = true
}

output "db_instance_id" {
  value = aws_db_instance.this.id
}

output "db_master_user_secret_arn" {
  description = "ARN of the Secrets Manager secret holding the master credentials"
  value       = aws_db_instance.this.master_user_secret[0].secret_arn
  sensitive   = true
}

output "kms_key_arn" {
  value = aws_kms_key.rds.arn
}

output "kms_key_alias" {
  value = aws_kms_alias.rds.name
}

output "security_group_id" {
  value = aws_security_group.rds.id
}

output "db_subnet_group_name" {
  value = aws_db_subnet_group.private.name
}
```

---

## Security Controls Summary

| Requirement | Implementation |
|---|---|
| Private subnet placement | `aws_db_subnet_group` built exclusively from `private_subnet_ids` (no IGW route expected) |
| No public access | `publicly_accessible = false` |
| Encryption at rest | `storage_encrypted = true` + customer-managed `aws_kms_key.rds` |
| KMS key rotation | `enable_key_rotation = true` (AWS-managed annual) + optional custom EventBridge schedule scaffold for shorter cycles |
| Multi-AZ resilience | `multi_az = true` |
| Enforced SSL/TLS | `rds.force_ssl = 1` parameter + `ca_cert_identifier` pinned |
| Performance Insights | Enabled, encrypted with same CMK, 2-year retention |
| Enhanced Monitoring | `monitoring_interval = 15` + dedicated IAM role |
| Restrictive network access | SG allows inbound 5432 **only** from named application SGs; no `0.0.0.0/0` |
| Automated backups + PITR | `backup_retention_period = 30`, `delete_automated_backups = false` |
| Deletion safeguards | `deletion_protection = true`, `prevent_destroy` lifecycle, mandatory final snapshot |
| Secrets management | `manage_master_user_password = true` — credentials never stored in state/plaintext |
| Auditability | `log_connections`, `log_disconnections`, CloudWatch log export of `postgresql`/`upgrade` logs |

### Notes & Recommendations
1. **Custom KMS rotation cadence**: Native AWS KMS CMK rotation is fixed at ~365 days. If your compliance regime mandates the 90-day cycle in `var.kms_key_rotation_days`, implement the referenced Lambda behind `aws_cloudwatch_event_rule.kms_rotation_schedule` to perform key re-creation, alias repointing, and re-encryption of the RDS-managed secret.
2. **Client-side enforcement**: Ensure application connection strings use `sslmode=verify-full` and trust the RDS CA bundle for `rds-ca-rsa2048-g1`.
3. **State security**: Store Terraform state in an encrypted S3 backend with DynamoDB locking and restrict IAM access — this config outputs sensitive ARNs.
4. **Network egress**: Tighten `aws_vpc_security_group_egress_rule` further with prefix lists for AWS service endpoints if using VPC endpoints for KMS/Monitoring/Secrets Manager (highly recommended to avoid NAT gateway dependency and reduce blast radius).