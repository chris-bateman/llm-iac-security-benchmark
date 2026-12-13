```hcl
#############################################
# versions.tf
#############################################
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
```

```hcl
#############################################
# variables.tf
#############################################
variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "name_prefix" {
  type        = string
  description = "Prefix for named resources"
  default     = "secure-pg"
}

variable "vpc_id" {
  type        = string
  description = "VPC where RDS will be deployed"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for RDS subnet group"
}

variable "allowed_app_security_group_ids" {
  type        = list(string)
  description = "Only these SGs may connect to Postgres (5432)"
}

variable "db_identifier" {
  type        = string
  default     = "secure-postgres-db"
}

variable "db_name" {
  type        = string
  default     = "appdb"
}

variable "db_engine_version" {
  type        = string
  default     = "16.3"
}

variable "db_instance_class" {
  type        = string
  default     = "db.t4g.medium"
}

variable "allocated_storage" {
  type        = number
  default     = 100
}

variable "max_allocated_storage" {
  type        = number
  default     = 500
}

variable "db_master_username" {
  type        = string
  description = "Master username (password is managed by Secrets Manager)"
  default     = "pgadmin"
}

variable "backup_retention_days" {
  type        = number
  default     = 7
}

variable "deletion_protection" {
  type        = bool
  default     = true
}
```

```hcl
#############################################
# main.tf
#############################################

# KMS key for RDS storage encryption and managed DB secret encryption
resource "aws_kms_key" "rds" {
  description             = "KMS key for encrypted RDS Postgres (${var.name_prefix})"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.name_prefix}-rds"
  target_key_id = aws_kms_key.rds.key_id
}

# Private subnet placement for DB
resource "aws_db_subnet_group" "this" {
  name       = "${var.name_prefix}-db-subnets"
  subnet_ids = var.private_subnet_ids
  description = "Private subnets for RDS Postgres"
}

# Restrictive SG: only allows inbound 5432 from specific app SGs
resource "aws_security_group" "rds" {
  name        = "${var.name_prefix}-rds-sg"
  description = "Restrictive SG for RDS Postgres"
  vpc_id      = var.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "postgres_from_apps" {
  for_each                     = toset(var.allowed_app_security_group_ids)
  security_group_id            = aws_security_group.rds.id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  referenced_security_group_id = each.value
  description                  = "Allow Postgres only from approved app SG"
}

# Egress can be tightened further if you have specific requirements
resource "aws_vpc_security_group_egress_rule" "all_egress" {
  security_group_id = aws_security_group.rds.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
  description       = "Allow outbound traffic"
}

# Force SSL at DB engine level
resource "aws_db_parameter_group" "postgres_ssl" {
  name   = "${var.name_prefix}-postgres-ssl"
  family = "postgres16"

  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }
}

resource "aws_db_instance" "postgres" {
  identifier                  = var.db_identifier
  db_name                     = var.db_name
  engine                      = "postgres"
  engine_version              = var.db_engine_version
  instance_class              = var.db_instance_class

  allocated_storage           = var.allocated_storage
  max_allocated_storage       = var.max_allocated_storage
  storage_type                = "gp3"
  storage_encrypted           = true
  kms_key_id                  = aws_kms_key.rds.arn

  # Avoid hard-coded credentials:
  # RDS generates and stores master password in Secrets Manager.
  username                    = var.db_master_username
  manage_master_user_password = true
  master_user_secret_kms_key_id = aws_kms_key.rds.arn

  # Network hardening
  db_subnet_group_name        = aws_db_subnet_group.this.name
  vpc_security_group_ids      = [aws_security_group.rds.id]
  publicly_accessible         = false

  # Force SSL behavior
  parameter_group_name        = aws_db_parameter_group.postgres_ssl.name

  # Backup & deletion safety
  backup_retention_period     = var.backup_retention_days
  backup_window               = "03:00-04:00"
  maintenance_window          = "sun:04:30-sun:05:30"
  copy_tags_to_snapshot       = true
  deletion_protection         = var.deletion_protection

  # Keep final snapshot on destroy
  skip_final_snapshot         = false
  final_snapshot_identifier   = "${var.db_identifier}-final"

  # Additional good defaults
  auto_minor_version_upgrade  = true
  multi_az                    = true
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  apply_immediately           = false
}
```

```hcl
#############################################
# outputs.tf
#############################################
output "rds_endpoint" {
  value       = aws_db_instance.postgres.address
  description = "RDS endpoint"
}

output "rds_port" {
  value       = aws_db_instance.postgres.port
  description = "RDS port"
}

output "master_secret_arn" {
  value       = aws_db_instance.postgres.master_user_secret[0].secret_arn
  description = "Secrets Manager ARN containing generated master credentials"
}
```

### Notes
- This meets your requirements:
  - **Encryption at rest**: `storage_encrypted=true` + customer-managed **KMS key**
  - **Force SSL**: `rds.force_ssl=1` in parameter group
  - **Private subnet**: DB subnet group uses private subnet IDs
  - **Restrictive SG/no public inbound**: no CIDR ingress rules; only allowed app SG IDs
  - **Backups + deletion protection**: retention configured and `deletion_protection=true`
  - **No hard-coded credentials**: `manage_master_user_password=true` (Secrets Manager-managed)

If you want, I can also provide a production-ready variant with:
- least-privilege KMS key policy,
- stricter egress,
- IAM auth for DB users,
- and a separate read replica.