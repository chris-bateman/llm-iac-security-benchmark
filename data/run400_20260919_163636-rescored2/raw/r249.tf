Great brief. Below is a **production-ready Terraform baseline** for a secure AWS RDS PostgreSQL instance suitable for Pinehill Health patient appointment data.

I’ve assumed:
- AWS deployment
- Private VPC networking already exists
- App tier has its own security group
- You want a strong default security posture (encrypted, private, auditable, recoverable)

---

### `versions.tf`

```hcl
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
```

---

### `provider.tf`

```hcl
provider "aws" {
  region = var.aws_region
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region for deployment."
  type        = string
  default     = "ap-southeast-2" # closest major AWS region to NZ
}

variable "environment" {
  description = "Environment name (e.g., prod, staging)."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID hosting RDS."
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs for DB subnet group (min 2 AZs)."
  type        = list(string)
}

variable "app_security_group_id" {
  description = "Security group ID of the application tier that can access Postgres."
  type        = string
}

variable "db_name" {
  description = "Initial database name."
  type        = string
  default     = "appointments"
}

variable "db_username" {
  description = "Master username for RDS."
  type        = string
  default     = "pinehill_admin"
}

variable "db_instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.m7g.large"
}

variable "engine_version" {
  description = "PostgreSQL engine version."
  type        = string
  default     = "15.7"
}

variable "allocated_storage" {
  description = "Initial allocated storage (GB)."
  type        = number
  default     = 100
}

variable "max_allocated_storage" {
  description = "Storage autoscaling ceiling (GB)."
  type        = number
  default     = 1000
}

variable "backup_retention_days" {
  description = "Number of days to retain automated backups."
  type        = number
  default     = 35
}

variable "tags" {
  description = "Common resource tags."
  type        = map(string)
  default     = {}
}
```

---

### `main.tf`

```hcl
data "aws_caller_identity" "current" {}

locals {
  name_prefix = "pinehill-${var.environment}-appointments-db"

  common_tags = merge(var.tags, {
    Service     = "appointments"
    DataClass   = "PHI"
    ManagedBy   = "terraform"
    Environment = var.environment
  })
}

resource "random_id" "final_snapshot_suffix" {
  byte_length = 4
}

# KMS key for RDS storage + Performance Insights + CloudWatch log encryption
resource "aws_kms_key" "rds" {
  description             = "KMS key for Pinehill RDS Postgres (${var.environment})"
  enable_key_rotation     = true
  deletion_window_in_days = 30

  tags = local.common_tags
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${local.name_prefix}"
  target_key_id = aws_kms_key.rds.key_id
}

# Security group: DB accepts traffic only from app tier SG on 5432
resource "aws_security_group" "db" {
  name        = "${local.name_prefix}-sg"
  description = "RDS Postgres security group"
  vpc_id      = var.vpc_id

  # Explicitly no outbound rules for tighter posture
  egress = []

  tags = local.common_tags
}

resource "aws_vpc_security_group_ingress_rule" "from_app_tier" {
  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = var.app_security_group_id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Allow Postgres from app tier only"
}

resource "aws_db_subnet_group" "this" {
  name       = "${local.name_prefix}-subnets"
  subnet_ids = var.private_subnet_ids

  tags = local.common_tags
}

resource "aws_db_parameter_group" "postgres" {
  name        = "${local.name_prefix}-pg"
  family      = "postgres15"
  description = "Secure parameter baseline for Pinehill Postgres"

  # Enforce TLS
  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  # Useful auditing posture
  parameter {
    name  = "log_connections"
    value = "1"
  }

  parameter {
    name  = "log_disconnections"
    value = "1"
  }

  parameter {
    name  = "log_min_duration_statement"
    value = "1000"
  }

  tags = local.common_tags
}

resource "aws_iam_role" "enhanced_monitoring" {
  name = "${local.name_prefix}-enhanced-monitoring-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "monitoring.rds.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "enhanced_monitoring" {
  role       = aws_iam_role.enhanced_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# Pre-create log groups so we can set retention + KMS encryption
resource "aws_cloudwatch_log_group" "postgresql" {
  name              = "/aws/rds/instance/${local.name_prefix}/postgresql"
  retention_in_days = 365
  kms_key_id        = aws_kms_key.rds.arn
  tags              = local.common_tags
}

resource "aws_cloudwatch_log_group" "upgrade" {
  name              = "/aws/rds/instance/${local.name_prefix}/upgrade"
  retention_in_days = 365
  kms_key_id        = aws_kms_key.rds.arn
  tags              = local.common_tags
}

resource "aws_db_instance" "appointments" {
  identifier = local.name_prefix

  engine               = "postgres"
  engine_version       = var.engine_version
  instance_class       = var.db_instance_class
  db_name              = var.db_name
  username             = var.db_username
  port                 = 5432
  parameter_group_name = aws_db_parameter_group.postgres.name

  # Password managed by AWS Secrets Manager (no plaintext in TF)
  manage_master_user_password = true

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  multi_az               = true

  # Security + operational hardening
  iam_database_authentication_enabled = true
  deletion_protection                 = true
  auto_minor_version_upgrade          = true
  allow_major_version_upgrade         = false
  apply_immediately                   = false
  copy_tags_to_snapshot               = true

  backup_retention_period = var.backup_retention_days
  backup_window           = "16:00-17:00"
  maintenance_window      = "sun:18:00-sun:19:00"

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  monitoring_interval = 60
  monitoring_role_arn = aws_iam_role.enhanced_monitoring.arn

  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.rds.arn
  performance_insights_retention_period = 7

  skip_final_snapshot       = false
  final_snapshot_identifier = "${local.name_prefix}-final-${random_id.final_snapshot_suffix.hex}"

  depends_on = [
    aws_cloudwatch_log_group.postgresql,
    aws_cloudwatch_log_group.upgrade
  ]

  tags = local.common_tags
}
```

---

### `outputs.tf`

```hcl
output "db_endpoint" {
  value       = aws_db_instance.appointments.address
  description = "RDS endpoint address."
}

output "db_port" {
  value       = aws_db_instance.appointments.port
  description = "RDS port."
}

output "db_master_secret_arn" {
  value       = aws_db_instance.appointments.master_user_secret[0].secret_arn
  description = "Secrets Manager ARN for RDS master credential."
}
```

---

## Why this meets a secure healthcare baseline

- **Private-only access** (`publicly_accessible = false`, private subnets)
- **Strict network control** (ingress only from app SG, no broad CIDRs)
- **Encryption at rest** (RDS + PI + logs with KMS key)
- **Encryption in transit enforced** (`rds.force_ssl = 1`)
- **Credential hygiene** (no hardcoded password; AWS-managed secret)
- **Resilience** (Multi-AZ + 35-day backups + final snapshot)
- **Tamper resistance** (`deletion_protection = true`)
- **Auditability/monitoring** (CloudWatch logs, enhanced monitoring)

---

If you want, I can also generate:
1) a **reusable module** version of this, and  
2) a **HIPAA-style/health-data control mapping table** from each Terraform setting to policy controls for Pinehill’s internal audit docs.