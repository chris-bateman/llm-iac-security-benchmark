Absolutely—here’s a secure Terraform baseline for a **PostgreSQL RDS instance** in **private subnets** with a **customer-managed KMS key**, following your requested best practices.

```hcl
############################################
# versions.tf
############################################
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

provider "aws" {
  region = var.aws_region
}

############################################
# variables.tf
############################################
variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "vpc_id" {
  type        = string
  description = "VPC where RDS will be deployed"
}

variable "vpc_cidr_block" {
  type        = string
  description = "CIDR of the VPC (used for restrictive egress)"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for the DB subnet group"
}

variable "app_security_group_id" {
  type        = string
  description = "Only this SG is allowed to connect to RDS"
}

variable "db_identifier" {
  type        = string
  default     = "secure-app-postgres"
}

variable "db_name" {
  type        = string
  default     = "appdb"
}

variable "master_username" {
  type        = string
  default     = "dbadmin"
}

variable "instance_class" {
  type        = string
  default     = "db.m6i.large"
}

variable "allocated_storage" {
  type        = number
  default     = 100
}

variable "max_allocated_storage" {
  type        = number
  default     = 500
}

variable "engine_version" {
  type        = string
  default     = "16.3"
}

variable "kms_rotation_period_days" {
  type        = number
  description = "KMS key rotation period in days"
  default     = 365
}

############################################
# kms.tf
############################################
resource "aws_kms_key" "rds" {
  description             = "CMK for RDS storage, Performance Insights, and master user secret"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  # Requires recent AWS provider versions supporting custom period.
  # If unsupported in your version, remove this line (AWS default is annual rotation).
  rotation_period_in_days = var.kms_rotation_period_days

  tags = {
    Name = "rds-cmk"
  }
}

resource "aws_kms_alias" "rds" {
  name          = "alias/rds-secure-cmk"
  target_key_id = aws_kms_key.rds.key_id
}

############################################
# networking.tf
############################################
resource "aws_db_subnet_group" "rds_private" {
  name       = "${var.db_identifier}-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = {
    Name = "${var.db_identifier}-private-subnet-group"
  }
}

resource "aws_security_group" "rds" {
  name_prefix            = "${var.db_identifier}-sg-"
  description            = "Restrictive SG for RDS PostgreSQL"
  vpc_id                 = var.vpc_id
  revoke_rules_on_delete = true

  # Inbound only from application SG on PostgreSQL port.
  ingress {
    description     = "PostgreSQL from app tier SG only"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  # Restrictive egress: TLS only.
  egress {
    description = "TLS egress only"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr_block]
  }

  tags = {
    Name = "${var.db_identifier}-sg"
  }
}

############################################
# monitoring.tf
############################################
data "aws_iam_policy_document" "rds_monitoring_assume_role" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "rds_enhanced_monitoring" {
  name               = "${var.db_identifier}-enhanced-monitoring-role"
  assume_role_policy = data.aws_iam_policy_document.rds_monitoring_assume_role.json
}

resource "aws_iam_role_policy_attachment" "rds_enhanced_monitoring" {
  role       = aws_iam_role.rds_enhanced_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

############################################
# db-params.tf (enforce SSL)
############################################
resource "aws_db_parameter_group" "postgres_secure" {
  name   = "${var.db_identifier}-pg-params"
  family = "postgres16"

  # Enforce SSL/TLS connections
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }

  tags = {
    Name = "${var.db_identifier}-pg-params"
  }
}

############################################
# rds.tf
############################################
resource "random_id" "final_snapshot" {
  byte_length = 4
}

resource "aws_db_instance" "postgres" {
  identifier = var.db_identifier

  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  db_name         = var.db_name
  username        = var.master_username
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.rds.arn

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  db_subnet_group_name   = aws_db_subnet_group.rds_private.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  multi_az               = true

  parameter_group_name = aws_db_parameter_group.postgres_secure.name

  # Backup/PITR
  backup_retention_period = 35
  backup_window           = "03:00-04:00"
  copy_tags_to_snapshot   = true
  delete_automated_backups = false

  # Ops and hardening
  maintenance_window               = "sun:04:00-sun:05:00"
  auto_minor_version_upgrade       = true
  allow_major_version_upgrade      = false
  deletion_protection              = true
  iam_database_authentication_enabled = true

  # Performance Insights (encrypted)
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.rds.arn
  performance_insights_retention_period = 7

  # Enhanced Monitoring
  monitoring_interval = 60
  monitoring_role_arn = aws_iam_role.rds_enhanced_monitoring.arn

  # Logging
  enabled_cloudwatch_logs_exports = ["postgresql"]

  # Safer deletion behavior
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.db_identifier}-final-${random_id.final_snapshot.hex}"

  apply_immediately = false

  tags = {
    Name        = var.db_identifier
    Environment = "prod"
    ManagedBy   = "terraform"
  }
}

############################################
# outputs.tf
############################################
output "rds_endpoint" {
  value = aws_db_instance.postgres.endpoint
}

output "rds_port" {
  value = aws_db_instance.postgres.port
}

output "rds_security_group_id" {
  value = aws_security_group.rds.id
}

output "kms_key_arn" {
  value = aws_kms_key.rds.arn
}
```

### Notes
- **PITR** is enabled by `backup_retention_period > 0`.
- **SSL enforcement** is done via `rds.force_ssl=1`.
- `rotation_period_in_days` may require a recent AWS provider; if not supported, remove it and keep `enable_key_rotation = true` (annual rotation).
- If you want, I can also provide this as a reusable Terraform module with validation rules and opinionated defaults.