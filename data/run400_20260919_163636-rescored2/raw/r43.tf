# Terraform Configuration: RDS Instance with KMS Encryption in Private Subnets

Below is a complete, production-ready Terraform configuration that provisions:
- A customer-managed KMS key for encryption
- A DB subnet group using private subnets
- A security group restricting access
- An encrypted RDS instance

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
└── terraform.tfvars
```

---

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources"
  type        = string
  default     = "us-east-1"
}

variable "vpc_id" {
  description = "VPC ID where RDS will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group"
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to access the database"
  type        = list(string)
  default     = []
}

variable "allowed_security_group_ids" {
  description = "Security group IDs allowed to access the database (e.g., app tier SG)"
  type        = list(string)
  default     = []
}

variable "db_engine" {
  description = "Database engine"
  type        = string
  default     = "postgres"
}

variable "db_engine_version" {
  description = "Database engine version"
  type        = string
  default     = "16.3"
}

variable "db_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.medium"
}

variable "db_name" {
  description = "Initial database name"
  type        = string
  default     = "appdb"
}

variable "db_username" {
  description = "Master username for the database"
  type        = string
  default     = "dbadmin"
  sensitive   = true
}

variable "allocated_storage" {
  description = "Allocated storage in GB"
  type        = number
  default     = 50
}

variable "max_allocated_storage" {
  description = "Maximum storage for autoscaling (GB)"
  type        = number
  default     = 200
}

variable "multi_az" {
  description = "Enable Multi-AZ deployment"
  type        = bool
  default     = true
}

variable "backup_retention_period" {
  description = "Number of days to retain backups"
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Enable deletion protection"
  type        = bool
  default     = true
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "project_name" {
  description = "Project name used for tagging/naming"
  type        = string
  default     = "myapp"
}
```

---

## `main.tf`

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

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ---------------------------------------------------------------------------
# Generate a secure random password for the DB master user
# ---------------------------------------------------------------------------
resource "random_password" "db_master_password" {
  length           = 24
  special          = true
  override_special = "!#$%^&*()-_=+[]{}<>:?"
}

# ---------------------------------------------------------------------------
# Store the generated password securely in Secrets Manager
# ---------------------------------------------------------------------------
resource "aws_secretsmanager_secret" "db_credentials" {
  name        = "${var.project_name}-${var.environment}-rds-credentials"
  description = "Master credentials for RDS instance"
  kms_key_id  = aws_kms_key.rds_key.arn

  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "db_credentials" {
  secret_id = aws_secretsmanager_secret.db_credentials.id
  secret_string = jsonencode({
    username = var.db_username
    password = random_password.db_master_password.result
  })
}

# ---------------------------------------------------------------------------
# Customer-Managed KMS Key for RDS Encryption
# ---------------------------------------------------------------------------
resource "aws_kms_key" "rds_key" {
  description             = "Customer-managed KMS key for ${var.project_name}-${var.environment} RDS encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableRootAccountPermissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowRDSServiceUse"
        Effect = "Allow"
        Principal = {
          Service = "rds.amazonaws.com"
        }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:DescribeKey",
          "kms:CreateGrant"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:ViaService" = "rds.${var.aws_region}.amazonaws.com"
          }
        }
      }
    ]
  })

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${var.environment}-rds-kms-key"
  })
}

resource "aws_kms_alias" "rds_key_alias" {
  name          = "alias/${var.project_name}-${var.environment}-rds"
  target_key_id = aws_kms_key.rds_key.key_id
}

# ---------------------------------------------------------------------------
# DB Subnet Group (Private Subnets Only)
# ---------------------------------------------------------------------------
resource "aws_db_subnet_group" "rds_subnet_group" {
  name        = "${var.project_name}-${var.environment}-db-subnet-group"
  description = "Private subnet group for RDS instance"
  subnet_ids  = var.private_subnet_ids

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${var.environment}-db-subnet-group"
  })
}

# ---------------------------------------------------------------------------
# Security Group for RDS
# ---------------------------------------------------------------------------
resource "aws_security_group" "rds_sg" {
  name_prefix = "${var.project_name}-${var.environment}-rds-sg-"
  description = "Security group for RDS instance - restricts inbound to app tier"
  vpc_id      = var.vpc_id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${var.environment}-rds-sg"
  })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_security_group_rule" "rds_ingress_cidr" {
  count             = length(var.allowed_cidr_blocks) > 0 ? 1 : 0
  type              = "ingress"
  from_port         = local.db_port
  to_port           = local.db_port
  protocol          = "tcp"
  cidr_blocks       = var.allowed_cidr_blocks
  security_group_id = aws_security_group.rds_sg.id
  description       = "Allow DB access from specified CIDR blocks"
}

resource "aws_security_group_rule" "rds_ingress_sg" {
  count                    = length(var.allowed_security_group_ids)
  type                     = "ingress"
  from_port                = local.db_port
  to_port                  = local.db_port
  protocol                 = "tcp"
  source_security_group_id = var.allowed_security_group_ids[count.index]
  security_group_id        = aws_security_group.rds_sg.id
  description              = "Allow DB access from application security group"
}

resource "aws_security_group_rule" "rds_egress" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.rds_sg.id
  description       = "Allow all outbound traffic"
}

# ---------------------------------------------------------------------------
# RDS Parameter Group (optional but recommended for custom settings)
# ---------------------------------------------------------------------------
resource "aws_db_parameter_group" "rds_param_group" {
  name_prefix = "${var.project_name}-${var.environment}-pg-"
  family      = local.db_parameter_family

  tags = local.common_tags

  lifecycle {
    create_before_destroy = true
  }
}

# ---------------------------------------------------------------------------
# RDS Instance
# ---------------------------------------------------------------------------
resource "aws_db_instance" "rds_instance" {
  identifier     = "${var.project_name}-${var.environment}-db"
  engine         = var.db_engine
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  # Storage configuration
  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"

  # --- Encryption at rest using customer-managed KMS key ---
  storage_encrypted = true
  kms_key_id         = aws_kms_key.rds_key.arn

  # Database configuration
  db_name  = var.db_name
  username = var.db_username
  password = random_password.db_master_password.result
  port     = local.db_port

  # --- Network: private subnet group, no public access ---
  db_subnet_group_name   = aws_db_subnet_group.rds_subnet_group.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  publicly_accessible    = false

  parameter_group_name = aws_db_parameter_group.rds_param_group.name

  # High availability
  multi_az = var.multi_az

  # Backup configuration
  backup_retention_period = var.backup_retention_period
  backup_window           = "03:00-04:00"
  maintenance_window      = "mon:04:30-mon:05:30"
  copy_tags_to_snapshot   = true

  # Protection settings
  deletion_protection      = var.deletion_protection
  skip_final_snapshot      = false
  final_snapshot_identifier = "${var.project_name}-${var.environment}-final-snapshot-${formatdate("YYYYMMDD-hhmmss", timestamp())}"

  # Monitoring
  enabled_cloudwatch_logs_exports = local.cloudwatch_log_exports
  performance_insights_enabled    = true
  performance_insights_kms_key_id = aws_kms_key.rds_key.arn
  monitoring_interval             = 60
  monitoring_role_arn             = aws_iam_role.rds_monitoring_role.arn

  # Auto minor version upgrades
  auto_minor_version_upgrade = true

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-${var.environment}-rds"
  })

  lifecycle {
    ignore_changes = [
      password, # Managed via Secrets Manager after initial creation
      final_snapshot_identifier,
    ]
  }
}

# ---------------------------------------------------------------------------
# IAM Role for Enhanced Monitoring
# ---------------------------------------------------------------------------
resource "aws_iam_role" "rds_monitoring_role" {
  name = "${var.project_name}-${var.environment}-rds-monitoring-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "monitoring.rds.amazonaws.com"
        }
      }
    ]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring_policy" {
  role       = aws_iam_role.rds_monitoring_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# ---------------------------------------------------------------------------
# Local Values
# ---------------------------------------------------------------------------
locals {
  db_port = {
    postgres = 5432
    mysql    = 3306
    mariadb  = 3306
  }[var.db_engine]

  db_parameter_family = {
    postgres = "postgres16"
    mysql    = "mysql8.0"
    mariadb  = "mariadb10.11"
  }[var.db_engine]

  cloudwatch_log_exports = {
    postgres = ["postgresql", "upgrade"]
    mysql    = ["audit", "error", "general", "slowquery"]
    mariadb  = ["audit", "error", "general", "slowquery"]
  }[var.db_engine]

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}
```

---

## `outputs.tf`

```hcl
output "rds_instance_id" {
  description = "The RDS instance ID"
  value       = aws_db_instance.rds_instance.id
}

output "rds_instance_endpoint" {
  description = "The connection endpoint for the RDS instance"
  value       = aws_db_instance.rds_instance.endpoint
  sensitive   = true
}

output "rds_instance_arn" {
  description = "The ARN of the RDS instance"
  value       = aws_db_instance.rds_instance.arn
}

output "kms_key_id" {
  description = "The KMS key ID used for RDS encryption"
  value       = aws_kms_key.rds_key.key_id
}

output "kms_key_arn" {
  description = "The KMS key ARN used for RDS encryption"
  value       = aws_kms_key.rds_key.arn
}

output "db_subnet_group_name" {
  description = "The name of the DB subnet group"
  value       = aws_db_subnet_group.rds_subnet_group.name
}

output "rds_security_group_id" {
  description = "The security group ID attached to the RDS instance"
  value       = aws_security_group.rds_sg.id
}

output "secrets_manager_secret_arn" {
  description = "ARN of the Secrets Manager secret storing DB credentials"
  value       = aws_secretsmanager_secret.db_credentials.arn
}
```

---

## `terraform.tfvars` (Example)

```hcl
aws_region = "us-east-1"

vpc_id              = "vpc-0123456789abcdef0"
private_subnet_ids  = ["subnet-0123456789abcdef0", "subnet-0fedcba9876543210"]

allowed_security_group_ids = ["sg-0123456789abcdef0"] # e.g., app tier SG

db_engine         = "postgres"
db_engine_version = "16.3"
db_instance_class = "db.t3.medium"
db_name           = "appdb"
db_username       = "dbadmin"

allocated_storage      = 50
max_allocated_storage  = 200
multi_az               = true
backup_retention_period = 7
deletion_protection    = true

environment  = "prod"
project_name = "myapp"
```

---

## Key Security Features

| Feature | Implementation |
|---|---|
| **Encryption at rest** | `storage_encrypted = true` + customer-managed `kms_key_id` |
| **Private networking** | `publicly_accessible = false`, subnet group uses only private subnets |
| **Least-privilege access** | Security group restricts ingress to specific SGs/CIDRs only |
| **Credential management** | Random password generated and stored in Secrets Manager (encrypted with same KMS key) |
| **Key rotation** | `enable_key_rotation = true` on the KMS key |
| **Performance Insights encryption** | Also encrypted with the customer-managed KMS key |
| **Deletion protection** | Prevents accidental deletion in production |
| **Enhanced monitoring** | IAM role for detailed OS-level metrics |

## Usage

```bash
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

## Notes
- Ensure the referenced `vpc_id` and `private_subnet_ids` correspond to subnets **without** a route to an Internet Gateway (true private subnets), ideally with a NAT Gateway for outbound if needed.
- Adjust `db_engine_version`, `family`, and `cloudwatch_log_exports` in `locals` if you switch engines (e.g., to Aurora or SQL Server).
- For production, consider adding **Read Replicas**, **Automated Secret Rotation** (via Lambda), and **AWS Backup** integration.