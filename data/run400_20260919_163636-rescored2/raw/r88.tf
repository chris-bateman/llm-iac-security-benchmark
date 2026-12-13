Here is a complete, production-ready Terraform configuration standard adhering to cloud security best practices for AWS RDS PostgreSQL.

---

### Prerequisites / Setup (`versions.tf` & `variables.tf`)

```hcl
# versions.tf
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
```

```hcl
# variables.tf
variable "environment" {
  type        = string
  description = "Deployment environment (e.g., prod, staging)"
  default     = "prod"
}

variable "vpc_id" {
  type        = string
  description = "The ID of the VPC where the RDS instance will reside"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the DB subnet group"
}

variable "app_security_group_id" {
  type        = string
  description = "Security Group ID of the application instances allowed to connect to the database"
}

variable "db_name" {
  type        = string
  description = "Name of the default database to create"
  default     = "appdb"
}

variable "db_admin_username" {
  type        = string
  description = "Master username for the PostgreSQL database"
  default     = "pgadmin"
}
```

---

### Secure RDS Infrastructure (`main.tf`)

```hcl
# main.tf

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ------------------------------------------------------------------------------
# 1. KMS KEY FOR STORAGE ENCRYPTION
# ------------------------------------------------------------------------------
resource "aws_kms_key" "rds" {
  description             = "KMS Key for RDS PostgreSQL encryption at rest"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Environment = var.environment
    Name        = "kms-rds-${var.environment}"
  }
}

resource "aws_kms_alias" "rds" {
  name          = "alias/rds-${var.environment}"
  target_key_id = aws_kms_key.rds.key_id
}

# ------------------------------------------------------------------------------
# 2. RANDOM CREDENTIAL GENERATION & AWS SECRETS MANAGER
# ------------------------------------------------------------------------------
resource "random_password" "db_password" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_secretsmanager_secret" "db_credentials" {
  name                    = "${var.environment}/rds/postgres-credentials"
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
    username = var.db_admin_username
    password = random_password.db_password.result
    database = var.db_name
  })
}

# ------------------------------------------------------------------------------
# 3. DB SUBNET GROUP (PRIVATE SUBNETS ONLY)
# ------------------------------------------------------------------------------
resource "aws_db_subnet_group" "rds" {
  name        = "rds-private-subnet-group-${var.environment}"
  subnet_ids  = var.private_subnet_ids
  description = "Private subnets for RDS PostgreSQL instance"

  tags = {
    Environment = var.environment
  }
}

# ------------------------------------------------------------------------------
# 4. RESTRICTIVE SECURITY GROUP (NO PUBLIC INBOUND)
# ------------------------------------------------------------------------------
resource "aws_security_group" "rds" {
  name        = "rds-postgres-sg-${var.environment}"
  description = "Restrictive access to RDS PostgreSQL instance"
  vpc_id      = var.vpc_id

  # Ingress restricted to the specified Application Security Group only
  ingress {
    description     = "Allow PostgreSQL access from application security group"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  # No outbound rules necessary for DB unless specific outbound API access is required
  egress = []

  tags = {
    Environment = var.environment
    Name        = "sg-rds-${var.environment}"
  }
}

# ------------------------------------------------------------------------------
# 5. DB PARAMETER GROUP (ENFORCE TLS / SSL)
# ------------------------------------------------------------------------------
resource "aws_db_parameter_group" "postgres" {
  name        = "rds-postgres16-params-${var.environment}"
  family      = "postgres16"
  description = "Parameter group forcing SSL connections for PostgreSQL 16"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  # Log connections and disconnections for security auditing
  parameter {
    name  = "log_connections"
    value = "1"
  }

  parameter {
    name  = "log_disconnections"
    value = "1"
  }
}

# ------------------------------------------------------------------------------
# 6. RDS POSTGRESQL INSTANCE
# ------------------------------------------------------------------------------
resource "aws_db_instance" "postgres" {
  identifier = "rds-postgres-${var.environment}"

  # Engine settings
  engine         = "postgres"
  engine_version = "16.1"
  instance_class = "db.m6g.large"

  # Storage configuration
  allocated_storage     = 50
  max_allocated_storage = 500 # Auto-scaling storage up to 500GB
  storage_type          = "gp3"

  # Database configuration
  db_name  = var.db_name
  username = var.db_admin_username
  password = random_password.db_password.result

  # Network & Access Control
  db_subnet_group_name   = aws_db_subnet_group.rds.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false # Ensures no public IP assigned

  # Encryption & Authentication
  storage_encrypted                   = true
  kms_key_id                          = aws_kms_key.rds.arn
  iam_database_authentication_enabled = true

  # Parameter Group (SSL Enforcement)
  parameter_group_name = aws_db_parameter_group.postgres.name

  # Availability & High Availability
  multi_az = true

  # Backup & Maintenance Configuration
  backup_retention_period   = 30 # Retain automated backups for 30 days
  backup_window             = "03:00-04:00"
  maintenance_window        = "Mon:04:30-Mon:05:30"
  copy_tags_to_snapshot     = true
  skip_final_snapshot       = false
  final_snapshot_identifier = "rds-postgres-${var.environment}-final-snapshot"

  # Safety & Protection
  deletion_protection = true

  # Monitoring & Logging
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  performance_insights_enabled    = true
  performance_insights_kms_key_id = aws_kms_key.rds.arn

  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Environment = var.environment
  }
}
```

---

### Outputs (`outputs.tf`)

```hcl
# outputs.tf
output "db_instance_endpoint" {
  description = "The connection endpoint for the RDS PostgreSQL database"
  value       = aws_db_instance.postgres.endpoint
}

output "db_secrets_manager_arn" {
  description = "ARN of the Secrets Manager entry storing DB credentials"
  value       = aws_secretsmanager_secret.db_credentials.arn
}

output "kms_key_arn" {
  description = "ARN of the customer-managed KMS Key used for DB encryption"
  value       = aws_kms_key.rds.arn
}
```

---

### Cloud Security Best Practices Implemented

1. **Encryption at Rest**:
   * Uses a **Customer Managed KMS Key (`aws_kms_key`)** with automatic yearly key rotation enabled instead of default AWS managed keys.
   * Both database storage and Performance Insights are encrypted with this KMS key.

2. **Forced Transport Security (SSL/TLS)**:
   * Sets `rds.force_ssl = 1` inside a dedicated `aws_db_parameter_group`, rejecting non-encrypted connections.

3. **Network Isolation**:
   * Placement in an `aws_db_subnet_group` tied to **private subnets only**.
   * `publicly_accessible = false` ensures no direct route to the Internet.

4. **Least-Privilege Security Group**:
   * Restricts inbound port `5432` access **specifically to an Application Security Group ID** (e.g., ECS tasks, EKS worker nodes, or EC2 app instances) rather than CIDR blocks or `0.0.0.0/0`.
   * Outbound (egress) traffic is explicitly disabled by default for the database.

5. **Secrets Management**:
   * No hardcoded passwords. Utilizes `random_password` to generate a 32-character secret.
   * Dynamically stores connection strings and credentials securely in **AWS Secrets Manager**, encrypted via KMS.

6. **Data Protection & High Availability**:
   * `deletion_protection = true` and Terraform `prevent_destroy` protection blocks accidental instance destruction.
   * `multi_az = true` provides failover redundancy across Availability Zones.
   * Automated backups enabled with a 30-day retention window (`backup_retention_period = 30`).
   * Mandatory final snapshot configured prior to any intentional teardown (`skip_final_snapshot = false`).

7. **Audit & Observability**:
   * PostgreSQL log exports directly sent to **Amazon CloudWatch Logs**.
   * Enabled connection and disconnection logging parameters (`log_connections`, `log_disconnections`).
   * IAM DB Authentication enabled (`iam_database_authentication_enabled = true`).