Here's a secure Terraform configuration for an Amazon RDS instance that follows AWS security best practices. This configuration includes:

- Private subnet group (no public access)
- Customer-managed KMS key for encryption
- Multi-AZ deployment
- SSL enforcement
- Performance Insights & Enhanced Monitoring
- Restrictive security group
- Automated backups with PITR
- KMS key rotation (enabled via AWS-managed rotation policy)

---

### `main.tf`

```hcl
# ============================================
# Provider Configuration
# ============================================
terraform {
  required_version = ">= 1.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.region
}

# ============================================
# Variables
# ============================================
variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name (e.g., prod, staging)"
  type        = string
  default     = "prod"
}

variable "db_name" {
  description = "Name of the database"
  type        = string
  default     = "securedb"
}

variable "db_username" {
  description = "Master username for the database"
  type        = string
  sensitive   = true
}

variable "db_password" {
  description = "Master password for the database"
  type        = string
  sensitive   = true
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.medium"
}

# ============================================
# VPC & Subnets (Assumed to exist or created elsewhere)
# For demo: create minimal VPC + private subnets
# ============================================
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${var.environment}-vpc"
  }
}

resource "aws_subnet" "private" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.environment}-private-subnet-${count.index + 1}"
    # Tag for RDS subnet group
    "rds_subnet_group" = "private"
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

# ============================================
# KMS Key for RDS Encryption (Customer-Managed)
# ============================================
resource "aws_kms_key" "rds" {
  description             = "KMS key for RDS encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true  # Enables automatic annual rotation
  is_enabled              = true

  tags = {
    Name = "${var.environment}-rds-kms-key"
  }
}

# Key policy: Allow RDS and necessary IAM roles to use the key
resource "aws_kms_key_policy" "rds" {
  key_id = aws_kms_key.rds.id

  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "rds-kms-key-policy"
    Statement = [
      {
        Sid    = "Enable IAM User Permissions"
        Effect = "Allow"
        Principal = {
          IAM = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "Allow RDS to use the key"
        Effect = "Allow"
        Principal = {
          Service = "rds.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
      },
      {
        Sid    = "Allow CloudWatch Logs to use the key (for Enhanced Monitoring)"
        Effect = "Allow"
        Principal = {
          Service = "monitoring.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
      }
    ]
  })
}

# ============================================
# RDS Subnet Group (Private)
# ============================================
resource "aws_db_subnet_group" "private" {
  name       = "${var.environment}-rds-private-subnet-group"
  subnet_ids = aws_subnet.private[*].id

  tags = {
    Name = "${var.environment}-rds-private-subnet-group"
  }
}

# ============================================
# Security Group for RDS (Restrictive)
# ============================================
resource "aws_security_group" "rds" {
  name        = "${var.environment}-rds-sg"
  description = "Security group for RDS with restricted access"
  vpc_id      = aws_vpc.main.id

  # Allow inbound from application security group (example: only from app tier)
  # Replace with your actual app SG ID or use a more specific rule
  ingress {
    description = "MySQL from app tier"
    from_port   = 3306
    to_port     = 3306
    protocol    = "tcp"
    # For demo: allow from same VPC CIDR (restrict further in production!)
    cidr_blocks = [aws_vpc.main.cidr_block]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.environment}-rds-sg"
  }
}

# ============================================
# RDS Instance (Secure Configuration)
# ============================================
resource "aws_db_instance" "secure" {
  identifier = "${var.environment}-secure-rds"

  # Basic
  allocated_storage      = 100
  storage_type           = "gp3"
  engine                 = "mysql"
  engine_version         = "8.0"
  instance_class         = var.instance_class
  db_name                = var.db_name
  username               = var.db_username
  password               = var.db_password
  parameter_group_name   = aws_db_parameter_group.secure.name
  skip_final_snapshot    = false  # Required for production
  final_snapshot_identifier = "${var.environment}-secure-rds-final-snapshot"

  # Security & Compliance
  db_subnet_group_name   = aws_db_subnet_group.private.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  multi_az               = true
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rds.arn

  # Backups & Recovery
  backup_retention_period = 7
  backup_window           = "03:00-04:00"
  maintenance_window      = "Mon:04:00-Mon:05:00"
  copy_tags_to_snapshot   = true
  performance_insights_enabled          = true
  performance_insights_retention_period = 7
  monitoring_interval     = 60
  monitoring_role_arn     = aws_iam_role.rds_enhanced_monitoring.arn
  enable_cloudwatch_logs_exports = ["error", "general", "slowquery", "audit"]

  # SSL Enforcement
  # For MySQL: require SSL connections
  # Use parameter group to enforce (see below)
  # Also set ssl_mode = "verify-full" in client connections (not set here)

  # Avoids recreation on password change
  skip_destroy = false

  # Optional: Enable IAM auth (recommended for production)
  # iam_database_authentication_enabled = true

  tags = {
    Name = "${var.environment}-secure-rds"
    Environment = var.environment
  }
}

# ============================================
# DB Parameter Group (Enforce SSL)
# ============================================
resource "aws_db_parameter_group" "secure" {
  name   = "${var.environment}-rds-secure-params"
  family = "mysql8.0"

  dynamic "parameter" {
    for_each = {
      "require_secure_transport" = "ON"
      "ssl_mode"                 = "REQUIRED"
    }
    content {
      name  = parameter.key
      value = parameter.value
    }
  }

  tags = {
    Name = "${var.environment}-rds-secure-params"
  }
}

# ============================================
# Enhanced Monitoring IAM Role & Policy
# ============================================
data "aws_iam_policy_document" "rds_enhanced_monitoring" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["monitoring.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "rds_enhanced_monitoring" {
  name               = "${var.environment}-rds-enhanced-monitoring-role"
  assume_role_policy = data.aws_iam_policy_document.rds_enhanced_monitoring.json
}

resource "aws_iam_role_policy_attachment" "rds_enhanced_monitoring" {
  role       = aws_iam_role.rds_enhanced_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# ============================================
# KMS Key Rotation (Explicitly enabled)
# Note: `enable_key_rotation = true` in aws_kms_key.rds
# AWS rotates annually by default. To customize:
# Use aws_kms_key_rotation (optional, but not needed if enabled above)
# ============================================
# No additional resource needed — `enable_key_rotation = true` suffices.
# AWS rotates the key material annually automatically.

# Optional: Add a scheduled rotation (e.g., every 90 days) using CloudWatch Events + Lambda
# (Advanced: requires Lambda function and event rule — omitted for simplicity)
# For most use cases, AWS-managed annual rotation is sufficient.

# ============================================
# Outputs (Securely)
# ============================================
output "db_endpoint" {
  description = "RDS endpoint"
  value       = aws_db_instance.secure.endpoint
  sensitive   = true
}

output "db_security_group_id" {
  description = "Security group ID for RDS"
  value       = aws_security_group.rds.id
}

output "kms_key_arn" {
  description = "KMS key ARN used for RDS encryption"
  value       = aws_kms_key.rds.arn
}
```

---

### ✅ Security Best Practices Implemented

| Practice | Implementation |
|---------|----------------|
| **No Public Access** | `publicly_accessible = false` |
| **Private Subnet** | RDS in private subnet group (`aws_db_subnet_group`) |
| **Encryption at Rest** | `storage_encrypted = true`, `kms_key_id` (customer-managed) |
| **KMS Key Rotation** | `enable_key_rotation = true` (AWS rotates annually) |
| **Multi-AZ Resilience** | `multi_az = true` |
| **SSL Enforcement** | Custom DB parameter group sets `require_secure_transport = ON`, `ssl_mode = REQUIRED` |
| **Performance Insights** | `performance_insights_enabled = true`, retention = 7 days |
| **Enhanced Monitoring** | `monitoring_interval = 60`, IAM role with `AmazonRDSEnhancedMonitoringRole` |
| **Restrictive Security Group** | Ingress only from VPC CIDR (adjust for your app tier) |
| **Backups & PITR** | `backup_retention_period = 7`, `copy_tags_to_snapshot = true` |
| **Secure Secrets** | `sensitive = true` on `db_username`, `db_password` |
| **IAM Authentication Ready** | Commented `iam_database_authentication_enabled = true` (enable in production) |

---

### 🔐 Recommendations for Production

1. **Rotate DB credentials** using AWS Secrets Manager + Lambda rotation.
2. **Replace VPC CIDR ingress** with specific application security group IDs.
3. **Enable IAM DB Authentication** (`iam_database_authentication_enabled = true`) and use IAM tokens instead of passwords.
4. **Use Secrets Manager** for `db_username` and `db_password` (via `aws_secretsmanager_secret_version` and `aws_db_instance` `password` from secret).
5. **Add audit logging** via CloudWatch Logs exports and configure log retention.
6. **Enable RDS Performance Insights** with KMS encryption for insights data (already done).
7. **Set up CloudWatch Alarms** for `DatabaseConnections`, `CPUUtilization`, `FreeStorageSpace`, etc.

Let me know if you'd like the Secrets Manager integration or IAM DB auth enabled!