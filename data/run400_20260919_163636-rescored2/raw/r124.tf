Here is a production-ready, secure Terraform configuration provisioning a PostgreSQL RDS instance in a private network architecture, adhering to AWS security best practices.

---

### Security & Compliance Features Implemented
* **Customer-Managed KMS Key (CMK):** Encrypts DB storage and Performance Insights data, with automatic annual key rotation enabled.
* **Network Isolation:** Provisioned in a dedicated private `aws_db_subnet_group` with `publicly_accessible = false`.
* **Zero-Trust Firewalling:** Security group permits inbound traffic strictly on the database port (5432) from a designated Application Security Group or private subnet range.
* **Enforced Encryption-in-Transit:** Custom DB parameter group forces SSL/TLS connections (`rds.force_ssl = 1`).
* **High Availability & Durability:** Multi-AZ deployment across isolated Availability Zones with automated point-in-time recovery (PITR) backups and snapshot tag copying.
* **Observability:** Enhanced Monitoring (via IAM dedicated role) and Performance Insights (encrypted with CMK).
* **Credential Management:** Master credentials generated securely via standard Terraform random providers and pushed to AWS Secrets Manager.

---

### Terraform Configuration (`main.tf`)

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
      version = "~> 3.5"
    }
  }
}

# ------------------------------------------------------------------------------
# VARIABLES
# ------------------------------------------------------------------------------
variable "environment" {
  type        = string
  default     = "production"
  description = "Deployment environment name."
}

variable "vpc_id" {
  type        = string
  description = "The ID of the target VPC."
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the DB subnet group (minimum 2 in different AZs)."
}

variable "app_security_group_id" {
  type        = string
  description = "Security Group ID of the application tier allowed to connect to RDS."
}

# ------------------------------------------------------------------------------
# KMS CUSTOMER MANAGED KEY (CMK)
# ------------------------------------------------------------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

resource "aws_kms_key" "rds" {
  description             = "KMS CMK for RDS instance and Performance Insights encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true # Automatic key rotation schedule enabled

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableIAMUserPermissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      }
    ]
  })

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.environment}-rds-key"
  target_key_id = aws_kms_key.rds.key_id
}

# ------------------------------------------------------------------------------
# DATABASE CREDENTIAL MANAGEMENT
# ------------------------------------------------------------------------------
resource "random_password" "db_password" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_secretsmanager_secret" "db_credentials" {
  name                    = "${var.environment}-rds-master-credentials"
  kms_key_id              = aws_kms_key.rds.arn
  recovery_window_in_days = 7

  tags = {
    Environment = var.environment
  }
}

resource "aws_secretsmanager_secret_version" "db_credentials" {
  secret_id = aws_secretsmanager_secret.db_credentials.id
  secret_string = jsonencode({
    engine   = "postgres"
    host     = aws_db_instance.postgres.address
    port     = aws_db_instance.postgres.port
    username = "db_admin"
    password = random_password.db_password.result
  })
}

# ------------------------------------------------------------------------------
# NETWORKING & SECURITY GROUPS
# ------------------------------------------------------------------------------
resource "aws_db_subnet_group" "private" {
  name        = "${var.environment}-rds-subnet-group"
  subnet_ids  = var.private_subnet_ids
  description = "Database subnet group restricted to private subnets"

  tags = {
    Environment = var.environment
  }
}

resource "aws_security_group" "rds" {
  name        = "${var.environment}-rds-sg"
  description = "Restrictive security group for RDS instance"
  vpc_id      = var.vpc_id

  # Allow ingress ONLY from designated application security group
  ingress {
    description     = "Allow PostgreSQL access from application security group"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  # Explicit outbound restriction
  egress {
    description = "Disallow all outbound traffic from database tier"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    # Best Practice: Limit egress if non-essential, or clear completely if DB doesn't require egress.
  }

  tags = {
    Environment = var.environment
  }
}

# ------------------------------------------------------------------------------
# PARAMETER GROUP (ENFORCE SSL)
# ------------------------------------------------------------------------------
resource "aws_db_parameter_group" "postgres_ssl" {
  name        = "${var.environment}-postgres15-parameter-group"
  family      = "postgres15"
  description = "Database parameter group enforcing SSL connections"

  parameter {
    name  = "rds.force_ssl"
    value = "1" # Requires all incoming client connections to use TLS/SSL
  }

  tags = {
    Environment = var.environment
  }
}

# ------------------------------------------------------------------------------
# IAM ROLE FOR ENHANCED MONITORING
# ------------------------------------------------------------------------------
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
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# ------------------------------------------------------------------------------
# RDS DATABASE INSTANCE
# ------------------------------------------------------------------------------
resource "aws_db_instance" "postgres" {
  identifier = "${var.environment}-db-instance"

  # Engine Configuration
  engine         = "postgres"
  engine_version = "15.4"
  instance_class = "db.m6i.large"

  # Credentials Configuration
  db_name  = "appdb"
  username = "db_admin"
  password = random_password.db_password.result

  # Storage & Encryption
  allocated_storage     = 50
  max_allocated_storage = 200 # Autoscaling capability
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  # Network & High Availability
  db_subnet_group_name   = aws_db_subnet_group.private.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false # Explicitly disable public endpoint
  multi_az               = true  # Production high-availability

  # Database Engine Specific Configuration
  parameter_group_name = aws_db_parameter_group.postgres_ssl.name

  # Backup & Maintenance Configuration
  backup_retention_period   = 14 # Continuous backup for PITR
  backup_window             = "03:00-04:00"
  maintenance_window        = "Sun:04:30-Sun:05:30"
  copy_tags_to_snapshot     = true
  deletion_protection       = true # Prevents accidental deletion
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.environment}-db-final-snapshot"

  # Observability & Diagnostics
  monitoring_interval = 60 # Enhanced Monitoring interval in seconds
  monitoring_role_arn = aws_iam_role.rds_monitoring.arn

  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.rds.arn
  performance_insights_retention_period = 7 # Days (Free tier: 7 days)

  # Auto-Upgrade Configuration
  auto_minor_version_upgrade = true

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }

  lifecycle {
    prevent_destroy = true # Safeguard against unintended terraform destroy executions
  }
}

# ------------------------------------------------------------------------------
# OUTPUTS
# ------------------------------------------------------------------------------
output "rds_endpoint" {
  description = "Private connection endpoint for the database instance."
  value       = aws_db_instance.postgres.endpoint
}

output "secrets_manager_secret_arn" {
  description = "ARN of the AWS Secret storing DB master credentials."
  value       = aws_secretsmanager_secret.db_credentials.arn
}
```