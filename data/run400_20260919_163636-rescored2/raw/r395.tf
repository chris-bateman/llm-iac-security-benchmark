Here's a Terraform configuration that provisions an Amazon RDS instance in a private subnet group using a customer-managed KMS key, following infrastructure best practices:

```hcl
# Variables
variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "db_name" {
  description = "Name of the database"
  type        = string
  default     = "myappdb"
}

variable "db_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.medium"
}

variable "allocated_storage" {
  description = "Allocated storage in GB for the RDS instance"
  type        = number
  default     = 20
  validation {
    condition     = var.allocated_storage >= 20 && var.allocated_storage <= 65536
    error_message = "Allocated storage must be between 20 and 65536 GB."
  }
}

variable "master_username" {
  description = "Master username for the database"
  type        = string
  default     = "admin"
}

variable "master_password" {
  description = "Master password for the database"
  type        = string
  sensitive   = true
}

variable "vpc_id" {
  description = "ID of the VPC where the RDS instance will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs for the RDS instance"
  type        = list(string)
}

variable "security_group_ids" {
  description = "List of security group IDs to associate with the RDS instance"
  type        = list(string)
  default     = []
}

variable "kms_key_arn" {
  description = "ARN of the customer-managed KMS key for encryption"
  type        = string
  default     = ""
}

# Data sources
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# KMS Key (if not provided, create one - optional, but shown for completeness)
# Uncomment if you want Terraform to create the KMS key instead of using an existing one
/*
resource "aws_kms_key" "rds_encryption" {
  description             = "KMS key for RDS encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags = merge(var.common_tags, {
    Name = "${var.environment}-rds-encryption-key"
  })
}

resource "aws_kms_alias" "rds_encryption" {
  name          = "alias/${var.environment}-rds-encryption-key"
  target_key_id = aws_kms_key.rds_encryption.key_id
}
*/

# RDS Subnet Group
resource "aws_db_subnet_group" "rds" {
  name       = "${var.environment}-rds-subnet-group"
  subnet_ids = var.private_subnet_ids
  tags = merge(var.common_tags, {
    Name = "${var.environment}-rds-subnet-group"
  })
}

# RDS Instance
resource "aws_db_instance" "main" {
  identifier = "${var.environment}-rds-instance"

  # Basic configuration
  engine         = "mysql"
  engine_version = "8.0"
  instance_class = var.db_instance_class
  allocated_storage = var.allocated_storage

  db_name  = var.db_name
  username = var.master_username
  password = var.master_password

  # Network & Security
  db_subnet_group_name = aws_db_subnet_group.rds.name
  vpc_security_group_ids = concat(var.security_group_ids, [aws_security_group.rds.id])
  publicly_accessible   = false
  skip_final_snapshot   = false
  final_snapshot_identifier = "${var.environment}-rds-final-snapshot-${timestamp()}"

  # Availability & Backup
  multi_az               = true
  storage_type           = "gp3"
  storage_encrypted      = true
  kms_key_id             = var.kms_key_arn != "" ? var.kms_key_arn : null
  backup_retention_period = 7
  backup_target          = "region"
  maintenance_window     = "sun:03:00-sun:04:00"
  backup_window          = "03:00-04:00"
  auto_minor_version_upgrade = true

  # Performance & Monitoring
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = var.kms_key_arn != "" ? var.kms_key_arn : null
  monitoring_interval                   = 60
  monitoring_role_arn                   = aws_iam_role.rds_monitoring.arn
  enable_cloudwatch_logs_exports        = ["error", "general", "slowquery", "audit"]

  # Deletion protection
  deletion_protection = true

  # Tags
  tags = merge(var.common_tags, {
    Name = "${var.environment}-rds-instance"
  })
}

# Security Group for RDS (inbound only from application tier)
resource "aws_security_group" "rds" {
  name        = "${var.environment}-rds-sg"
  description = "Security group for RDS instance"
  vpc_id      = var.vpc_id

  ingress {
    description = "MySQL from application tier"
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    # Replace with your app tier security group(s) or CIDR
    # For demo: allow from same VPC (adjust as needed)
    cidr_blocks = [var.vpc_cidr_block]  # define vpc_cidr_block variable if needed
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic"
  }

  tags = merge(var.common_tags, {
    Name = "${var.environment}-rds-sg"
  })
}

# IAM Role for RDS Enhanced Monitoring
resource "aws_iam_role" "rds_monitoring" {
  name = "${var.environment}-rds-enhanced-monitoring-role"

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

  tags = merge(var.common_tags, {
    Name = "${var.environment}-rds-enhanced-monitoring-role"
  })
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# Common tags for resources
locals {
  common_tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
    Owner       = "platform-team"
    Service     = "rds"
    CostCenter  = "infrastructure"
  }
}

# Output
output "db_endpoint" {
  description = "The endpoint address of the RDS instance"
  value       = aws_db_instance.main.endpoint
}

output "db_instance_arn" {
  description = "The ARN of the RDS instance"
  value       = aws_db_instance.main.arn
}

output "db_subnet_group_name" {
  description = "The name of the RDS subnet group"
  value       = aws_db_subnet_group.rds.name
}
```

### Key Features & Best Practices Implemented:

1. **Parameterization**:
   - `allocated_storage` is a variable with validation (20–65536 GB).
   - Other configurable parameters: environment, DB name, instance class, etc.

2. **Customer-Managed KMS Key**:
   - Uses `kms_key_id` for storage encryption.
   - Uses `performance_insights_kms_key_id` for Performance Insights.
   - Supports both user-provided key (`var.kms_key_arn`) or can be extended to create one (commented example).

3. **Private Subnet Group**:
   - `aws_db_subnet_group` created with private subnets.
   - `publicly_accessible = false`.

4. **Security**:
   - RDS instance in private subnets.
   - Dedicated security group with minimal ingress (MySQL only from app tier).
   - `deletion_protection = true`.
   - `skip_final_snapshot = false` + auto-generated final snapshot on deletion.

5. **Monitoring & Observability**:
   - Enhanced Monitoring with IAM role.
   - CloudWatch Logs exports (error, general, slowquery, audit).
   - Performance Insights enabled.

6. **High Availability**:
   - `multi_az = true`.
   - `auto_minor_version_upgrade = true`.

7. **Tagging & Naming**:
   - Consistent naming: `<environment>-rds-*`.
   - Standardized tags (Environment, Owner, Service, etc.) via `local.common_tags`.

8. **Outputs**:
   - `db_endpoint`: Publicly exposed for application connection (note: endpoint is internal to VPC due to private subnet).
   - Additional useful outputs (ARN, subnet group name).

### Usage Notes:

- Ensure `var.private_subnet_ids` contains **private** subnets (i.e., routes to NAT, not IGW).
- Replace `cidr_blocks = [var.vpc_cidr_block]` in the security group with appropriate application-tier CIDRs or security group IDs.
- For production, consider using `aws_secretsmanager_secret` + `aws_secretsmanager_secret_version` instead of plain `master_password` variable.
- If using an existing KMS key, set `var.kms_key_arn`; otherwise, uncomment the KMS key creation block.

Let me know if you'd like a version using PostgreSQL, or with automated secret rotation!