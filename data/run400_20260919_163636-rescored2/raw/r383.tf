Here's a Terraform configuration that provisions an RDS PostgreSQL database following infrastructure best practices:

```hcl
# variables.tf
variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "db_name" {
  description = "Name of the database"
  type        = string
  default     = "appdb"
}

variable "db_instance_class" {
  description = "The instance class for the RDS instance"
  type        = string
  default     = "db.t3.micro"
}

variable "db_allocated_storage" {
  description = "The allocated storage size in GB"
  type        = number
  default     = 20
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

# main.tf
resource "aws_db_instance" "main" {
  identifier = "${var.environment}-${var.db_name}-db"

  # Database configuration
  engine         = "postgres"
  engine_version = "14.9"
  instance_class = var.db_instance_class
  allocated_storage = var.db_allocated_storage

  # Credentials
  username = var.db_username
  password = var.db_password

  # Database name
  db_name = var.db_name

  # Network configuration
  skip_final_snapshot = true  # Set to false for production
  publicly_accessible = false

  # Security groups
  vpc_security_group_ids = [aws_security_group.db.id]

  # Availability
  multi_az = false

  # Backup and maintenance
  backup_retention_period = 7
  backup_window         = "03:00-04:00"
  maintenance_window    = "Mon:04:00-Mon:05:00"

  # Storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.db.arn

  # Parameter group
  parameter_group_name = aws_db_parameter_group.main.name

  # Tags for cost allocation and ownership
  tags = {
    Name        = "${var.environment}-${var.db_name}-db"
    Environment = var.environment
    Service     = "database"
    Owner       = "platform-team"
    CostCenter  = "infrastructure"
    ManagedBy   = "terraform"
  }
}

# Security group for RDS
resource "aws_security_group" "db" {
  name        = "${var.environment}-${var.db_name}-db-sg"
  description = "Security group for RDS database"
  vpc_id      = var.vpc_id

  # Inbound rule for PostgreSQL from application security group
  ingress {
    description = "PostgreSQL from app servers"
    from_port   = 5432
    to_port     = 5432
    security_groups = [var.app_security_group_id]
    protocol    = "tcp"
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic"
  }

  tags = {
    Name        = "${var.environment}-${var.db_name}-db-sg"
    Environment = var.environment
    Service     = "database"
    Owner       = "platform-team"
    CostCenter  = "infrastructure"
    ManagedBy   = "terraform"
  }
}

# KMS key for encryption
resource "aws_kms_key" "db" {
  description             = "KMS key for RDS database encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name        = "${var.environment}-${var.db_name}-db-kms"
    Environment = var.environment
    Service     = "database"
    Owner       = "platform-team"
    CostCenter  = "infrastructure"
    ManagedBy   = "terraform"
  }
}

resource "aws_kms_alias" "db" {
  name          = "alias/${var.environment}-${var.db_name}-db"
  target_key_id = aws_kms_key.db.key_id
}

# DB Parameter group
resource "aws_db_parameter_group" "main" {
  name        = "${var.environment}-${var.db_name}-db-params"
  family      = "postgres14"
  description = "Custom parameter group for PostgreSQL"

  tags = {
    Name        = "${var.environment}-${var.db_name}-db-params"
    Environment = var.environment
    Service     = "database"
    Owner       = "platform-team"
    CostCenter  = "infrastructure"
    ManagedBy   = "terraform"
  }
}

# Outputs.tf
output "db_endpoint" {
  description = "The endpoint address of the RDS instance"
  value       = aws_db_instance.main.endpoint
}

output "db_instance_identifier" {
  description = "The RDS instance identifier"
  value       = aws_db_instance.main.identifier
}

output "db_security_group_id" {
  description = "The ID of the RDS security group"
  value       = aws_security_group.db.id
}

# Required variables for VPC configuration
variable "vpc_id" {
  description = "The VPC ID where the RDS instance will be deployed"
  type        = string
}

variable "app_security_group_id" {
  description = "The security group ID of the application servers that need access to the database"
  type        = string
}
```

**Key best practices implemented:**

1. **Consistent naming**: All resources use a consistent pattern: `{environment}-{resource-name}`

2. **Comprehensive tagging**: Every resource includes tags for:
   - Cost allocation (CostCenter, Environment)
   - Ownership (Owner)
   - Service identification (Service)
   - Management tracking (ManagedBy)
   - Resource identification (Name)

3. **Parameterized instance class**: The `db_instance_class` is exposed as an input variable with a sensible default

4. **Output for endpoint**: The `db_endpoint` output exposes the connection string for the database

5. **Security best practices**:
   - Storage encryption enabled with KMS
   - Password marked as sensitive
   - Security group restricts access to application servers
   - No public accessibility
   - KMS key rotation enabled

6. **Operational best practices**:
   - Backup retention configured
   - Maintenance and backup windows defined
   - Custom parameter group for future customization
   - GP3 storage for better performance/cost ratio

7. **Modularity**: Variables are separated into their own file, making the configuration reusable

**To use this configuration:**

1. Set required variables (especially `db_username`, `db_password`, `vpc_id`, and `app_security_group_id`)
2. For production, set `skip_final_snapshot = false` and add a `final_snapshot_identifier`
3. Consider adding `availability_zone` for single-AZ deployments or `availability_zone`/`availability_zones` for multi-AZ
4. Adjust `db_instance_class` based on your performance requirements

This configuration provides a solid foundation that can be extended with additional features like performance insights, enhanced monitoring, or integration with AWS Secrets Manager for credential management.