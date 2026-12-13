# Saltmarsh Banking — Secure RDS Transaction Database

Below is a production-grade Terraform configuration for a secure RDS instance storing core transaction records, aligned with a typical financial-services security baseline (encryption at rest with CMK, network isolation, no public access, auditing, backups, deletion protection).

**Note:** Adjust CIDR ranges, instance sizing, engine version, and tagging conventions to match Saltmarsh's actual environment/account structure before applying. Values like `var.environment`, VPC ID, and subnet IDs should come from your existing network module — don't hardcode them in real usage.

## 1. KMS Customer-Managed Key

```hcl
# kms.tf

resource "aws_kms_key" "rds_transactions" {
  description             = "CMK for Saltmarsh core transaction RDS encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.rds_kms_policy.json

  tags = {
    Name        = "saltmarsh-rds-transactions-cmk"
    Environment = var.environment
    DataClass   = "restricted-financial"
    Owner       = "data-infrastructure"
  }
}

resource "aws_kms_alias" "rds_transactions" {
  name          = "alias/saltmarsh-rds-transactions"
  target_key_id = aws_kms_key.rds_transactions.key_id
}

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "rds_kms_policy" {
  # Root account administrative access (required for KMS to remain manageable)
  statement {
    sid    = "EnableRootAccountAccess"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow RDS service to use the key on behalf of authorized principals
  statement {
    sid    = "AllowRDSServiceUse"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["rds.amazonaws.com"]
    }
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:CreateGrant",
      "kms:DescribeKey"
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  # Restrict key administration to a dedicated security/ops role
  statement {
    sid    = "AllowKeyAdministration"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [var.kms_admin_role_arn]
    }
    actions = [
      "kms:Create*", "kms:Describe*", "kms:Enable*", "kms:List*",
      "kms:Put*", "kms:Update*", "kms:Revoke*", "kms:Disable*",
      "kms:Get*", "kms:Delete*", "kms:TagResource", "kms:UntagResource",
      "kms:ScheduleKeyDeletion", "kms:CancelKeyDeletion"
    ]
    resources = ["*"]
  }
}
```

## 2. Network Isolation — DB Subnet Group & Security Group

```hcl
# network.tf

resource "aws_db_subnet_group" "transactions" {
  name       = "saltmarsh-transactions-db-subnet-group"
  subnet_ids = var.private_subnet_ids # must be private, no route to IGW

  tags = {
    Name        = "saltmarsh-transactions-db-subnet-group"
    Environment = var.environment
  }
}

resource "aws_security_group" "rds_transactions" {
  name        = "saltmarsh-rds-transactions-sg"
  description = "Restrict access to core transaction RDS instance"
  vpc_id      = var.vpc_id

  # No inline public ingress — access granted explicitly below
  tags = {
    Name        = "saltmarsh-rds-transactions-sg"
    Environment = var.environment
  }
}

# Allow only the application tier security group to connect on the DB port
resource "aws_security_group_rule" "app_to_rds" {
  type                     = "ingress"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  security_group_id        = aws_security_group.rds_transactions.id
  source_security_group_id = var.app_tier_security_group_id
  description               = "Allow app tier to reach PostgreSQL"
}

# Explicit, minimal egress (avoid default allow-all)
resource "aws_security_group_rule" "rds_egress_none" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  security_group_id = aws_security_group.rds_transactions.id
  cidr_blocks       = []
  description       = "No egress required for RDS instance"
}
```

## 3. Parameter Group (audit logging, enforced SSL)

```hcl
# parameter_group.tf

resource "aws_db_parameter_group" "transactions" {
  name   = "saltmarsh-transactions-pg"
  family = "postgres15"

  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }

  parameter {
    name  = "log_connections"
    value = "1"
  }

  parameter {
    name  = "log_disconnections"
    value = "1"
  }

  parameter {
    name  = "log_statement"
    value = "ddl" # log schema changes; use "all" only if audit volume is acceptable
  }

  tags = {
    Name        = "saltmarsh-transactions-pg"
    Environment = var.environment
  }
}
```

## 4. Secrets Manager for Credentials (no hardcoded passwords)

```hcl
# secrets.tf

resource "random_password" "db_master" {
  length           = 32
  special          = true
  override_special = "!#$%^&*()-_=+"
}

resource "aws_secretsmanager_secret" "db_master" {
  name       = "saltmarsh/rds/transactions/master-credentials"
  kms_key_id = aws_kms_key.rds_transactions.key_id

  tags = {
    Environment = var.environment
    DataClass   = "restricted-financial"
  }
}

resource "aws_secretsmanager_secret_version" "db_master" {
  secret_id = aws_secretsmanager_secret.db_master.id
  secret_string = jsonencode({
    username = "saltmarsh_txn_admin"
    password = random_password.db_master.result
  })
}
```

## 5. RDS Instance

```hcl
# rds.tf

resource "aws_db_instance" "transactions" {
  identifier     = "saltmarsh-core-transactions"
  engine         = "postgres"
  engine_version = "15.5"
  instance_class = var.db_instance_class

  # Storage & encryption
  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds_transactions.arn

  # Credentials sourced from Secrets Manager (bootstrap only)
  username = jsondecode(aws_secretsmanager_secret_version.db_master.secret_string)["username"]
  password = jsondecode(aws_secretsmanager_secret_version.db_master.secret_string)["password"]

  manage_master_user_password = false # explicit rotation handled via Secrets Manager + rotation lambda

  # Network isolation
  db_subnet_group_name   = aws_db_subnet_group.transactions.name
  vpc_security_group_ids = [aws_security_group.rds_transactions.id]
  publicly_accessible    = false
  multi_az               = true

  # Parameter group enforcing SSL + audit logging
  parameter_group_name = aws_db_parameter_group.transactions.name

  # Backups & recovery
  backup_retention_period = 35
  backup_window           = "02:00-03:00"
  maintenance_window      = "sun:03:30-sun:04:30"
  copy_tags_to_snapshot   = true
  delete_automated_backups = false

  # Protection against accidental/malicious deletion
  deletion_protection      = true
  skip_final_snapshot      = false
  final_snapshot_identifier = "saltmarsh-core-transactions-final-snapshot"

  # Logging & monitoring
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  monitoring_interval             = 60
  monitoring_role_arn             = aws_iam_role.rds_enhanced_monitoring.arn
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.rds_transactions.arn
  performance_insights_retention_period = 731 # ~2 years, adjust to retention policy

  auto_minor_version_upgrade = true

  tags = {
    Name        = "saltmarsh-core-transactions"
    Environment = var.environment
    DataClass   = "restricted-financial"
    Compliance  = "dnb-baseline" # tag per Saltmarsh's actual compliance framework reference
    Owner       = "data-infrastructure"
  }

  lifecycle {
    prevent_destroy = true
  }
}
```

## 6. Enhanced Monitoring IAM Role

```hcl
# iam.tf

data "aws_iam_policy_document" "rds_monitoring_assume" {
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
  name               = "saltmarsh-rds-transactions-monitoring-role"
  assume_role_policy = data.aws_iam_policy_document.rds_monitoring_assume.json
}

resource "aws_iam_role_policy_attachment" "rds_enhanced_monitoring" {
  role       = aws_iam_role.rds_enhanced_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}
```

## 7. Variables

```hcl
# variables.tf

variable "environment" {
  description = "Deployment environment (e.g. prod, staging)"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID where RDS resides"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs (no IGW route) for DB subnet group"
  type        = list(string)
  validation {
    condition     = length(var.private_subnet_ids) >= 2
    error_message = "At least two private subnets in different AZs are required for Multi-AZ RDS."
  }
}

variable "app_tier_security_group_id" {
  description = "Security group ID of the application tier allowed to reach the DB"
  type        = string
}

variable "kms_admin_role_arn" {
  description = "IAM role ARN authorized to administer the RDS CMK"
  type        = string
}

variable "db_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.r6g.large"
}

variable "db_allocated_storage" {
  type    = number
  default = 100
}

variable "db_max_allocated_storage" {
  type    = number
  default = 500
}
```

## Key Baseline Controls Implemented

| Control | Implementation |
|---|---|
| Encryption at rest | `storage_encrypted = true` with customer-managed KMS key (rotation enabled) |
| Encryption in transit | `rds.force_ssl = 1` parameter enforced |
| Network isolation | Private subnets only, `publicly_accessible = false`, security group scoped to app tier only |
| Least privilege | KMS key policy separates root/admin/service permissions; SG has no public ingress |
| No public egress by default | SG egress explicitly emptied instead of relying on AWS default allow-all |
| Credential management | Secrets Manager, no hardcoded passwords, secret itself encrypted with same CMK |
| Auditability | CloudWatch log exports, `log_connections`/`log_disconnections`/`log_statement` |
| Backup & recovery | 35-day retention, Multi-AZ, final snapshot on deletion |
| Deletion protection | `deletion_protection = true` + Terraform `prevent_destroy` lifecycle |
| Monitoring | Enhanced Monitoring (60s) + Performance Insights encrypted with CMK |

## Items to Confirm With CISO / Compliance Before Deploying

1. **Actual compliance tagging schema** — DNB (De Nederlandsche Bank) / GDPR data classification tags may follow a specific internal taxonomy; replace placeholder tags.
2. **Password rotation** — this config bootstraps credentials via Secrets Manager but does **not** wire up automatic rotation (Lambda rotation function); confirm whether IAM database authentication should be used instead of static passwords.
3. **Cross-region backup replication** — for DR/BCM requirements common in Dutch banking regulation, consider `aws_db_instance_automated_backups_replication`.
4. **VPC Flow Logs / GuardDuty RDS Protection** — network-layer detective controls sit outside this module but should be verified as enabled account-wide.
5. **Log retention destination** — confirm CloudWatch log group retention period and whether logs must ship to a centralized SIEM.

Want me to add the Secrets Manager rotation Lambda wiring, or an IAM-authentication variant instead of password-based auth?