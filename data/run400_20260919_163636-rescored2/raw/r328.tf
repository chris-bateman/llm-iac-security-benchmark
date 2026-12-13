Here's a secure Terraform configuration for an RDS PostgreSQL instance following AWS security best practices:

```hcl
# Variables (credentials managed externally)
variable "db_name" {
  type        = string
  description = "The name of the database"
  default     = "appdb"
}

variable "db_instance_identifier" {
  type        = string
  description = "The RDS instance identifier"
}

variable "db_username" {
  type        = string
  description = "The master username for the database"
  sensitive   = true
}

variable "db_password" {
  type        = string
  description = "The master password for the database"
  sensitive   = true
}

variable "vpc_id" {
  type        = string
  description = "The VPC ID where the RDS instance will be deployed"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the RDS instance"
}

# Retrieve KMS key for encryption (create or reference existing key)
data "aws_kms_key" "rds_encryption" {
  key_id = "alias/rds-encryption-key" # Replace with your KMS key alias or ID
}

# Security Group for RDS (no public access)
resource "aws_security_group" "rds_sg" {
  name        = "rds-secure-sg"
  description = "Security group for RDS with restricted access"
  vpc_id      = var.vpc_id

  # No inbound rules for public access - only allow from application tier
  # Inbound rule for PostgreSQL from application security group (example)
  ingress {
    description = "PostgreSQL from application tier"
    from_port   = 5432
    to_port     = 5432
    security_groups = [aws_security_group.app_sg[0].id] # Replace with your app SG ID
    protocol    = "tcp"
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "rds-secure-sg"
  }
}

# Application Security Group (example - for reference)
resource "aws_security_group" "app_sg" {
  name        = "app-secure-sg"
  description = "Security group for application tier"
  vpc_id      = var.vpc_id

  # Allow HTTPS from anywhere (example)
  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "app-secure-sg"
  }
}

# RDS Subnet Group (private subnets only)
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "rds-private-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = {
    Name = "RDS Private Subnet Group"
  }
}

# RDS Instance with security best practices
resource "aws_db_instance" "secure_postgres" {
  identifier           = var.db_instance_identifier
  allocated_storage    = 20
  storage_type         = "gp3"
  engine               = "postgres"
  engine_version       = "14.9" # Use latest patch version
  instance_class       = "db.t3.medium" # Adjust based on requirements
  db_name              = var.db_name
  username             = var.db_username
  password             = var.db_password
  parameter_group_name = "default.postgres14"
  skip_final_snapshot  = false # Always take final snapshot on deletion
  deletion_protection  = true  # Prevent accidental deletion
  publically_accessible  = false # Ensure no public access

  # Encryption at rest with KMS
  storage_encrypted = true
  kms_key_id        = data.aws_kms_key.rds_encryption.arn

  # SSL enforcement
  # Use parameter group to enforce SSL
  # Create custom parameter group for SSL enforcement
  # (See separate resource below)

  # Backup and maintenance
  backup_retention_period = 7
  backup_window           = "03:00-04:00"
  maintenance_window      = "Mon:04:00-Mon:05:00"
  copy_tags_to_snapshot   = true

  # Network configuration
  db_subnet_group_name    = aws_db_subnet_group.rds_subnet_group.name
  vpc_security_group_ids  = [aws_security_group.rds_sg.id]
  availability_zone       = var.private_subnet_ids[0] # Optional: specify AZ

  # Monitoring
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = data.aws_kms_key.rds_encryption.arn # Use same KMS key
  monitoring_interval                   = 60
  monitoring_role_arn                   = aws_iam_role.rds_monitoring.arn

  # Auto minor version upgrade
  auto_minor_version_upgrade = true

  # Tags
  tags = {
    Name        = "${var.db_instance_identifier}-db"
    Environment = "production"
    ManagedBy   = "terraform"
  }
}

# Custom parameter group to enforce SSL
resource "aws_db_parameter_group" "rds_ssl_params" {
  name        = "${var.db_instance_identifier}-ssl-params"
  family      = "postgres14"
  description = "Parameter group to enforce SSL connections"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  parameter {
    name  = "ssl"
    value = "on"
  }

  tags = {
    Name = "RDS SSL Enforcement"
  }
}

# Update RDS instance to use SSL parameter group
resource "null_resource" "update_rds_ssl" {
  triggers = {
    db_instance_id = aws_db_instance.secure_postgres.id
  }

  provisioner "local-exec" {
    command = "aws rds modify-db-instance --db-instance-identifier ${self.triggers.db_instance_id} --db-parameter-group-name ${aws_db_parameter_group.rds_ssl_params.name} --apply-immediately"
  }

  depends_on = [aws_db_instance.secure_postgres]
}

# IAM Role for RDS Enhanced Monitoring
resource "aws_iam_role" "rds_monitoring" {
  name = "rds-enhanced-monitoring-role"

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

resource "aws_iam_role_policy_attachment" "rds_monitoring_policy" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# Outputs (avoid sensitive data in outputs)
output "db_endpoint" {
  description = "The endpoint of the RDS instance"
  value       = aws_db_instance.secure_postgres.endpoint
}

output "db_instance_id" {
  description = "The RDS instance ID"
  value       = aws_db_instance.secure_postgres.id
}

output "db_security_group_id" {
  description = "The security group ID for the RDS instance"
  value       = aws_security_group.rds_sg.id
}
```

## Key Security Features Implemented:

1. **Encryption at Rest**: Enabled with KMS key (`storage_encrypted = true`, `kms_key_id`)

2. **SSL Enforcement**: Custom parameter group forces SSL connections (`rds.force_ssl = 1`)

3. **Network Security**:
   - Private subnet deployment via DB subnet group
   - Security group with no public inbound rules
   - Only allows access from application tier security group
   - `publically_accessible = false`

4. **Data Protection**:
   - `deletion_protection = true`
   - `skip_final_snapshot = false` (ensures backup on deletion)
   - `copy_tags_to_snapshot = true`

5. **Credential Security**:
   - Sensitive variables for username/password
   - No hard-coded credentials in configuration

6. **Monitoring & Maintenance**:
   - Enhanced monitoring enabled
   - Automated backups with 7-day retention
   - Auto minor version upgrades enabled
   - Performance Insights enabled

7. **IAM Integration**:
   - Separate IAM role for enhanced monitoring
   - KMS key usage for both storage encryption and Performance Insights

## Important Notes:

1. **KMS Key**: Replace `alias/rds-encryption-key` with your actual KMS key alias or ID. Create the key first if needed.

2. **Application Security Group**: Replace `aws_security_group.app_sg[0].id` with your actual application security group ID, or adjust the ingress rule to match your architecture.

3. **Password Management**: In production, consider using AWS Secrets Manager or Parameter Store instead of passing passwords directly:
   ```hcl
   # Alternative approach using Secrets Manager
   data "aws_secretsmanager_secret_version" "db_credentials" {
     secret_id = "rds/db-credentials"
   }
   
   password = jsondecode(data.aws_secretsmanager_secret_version.db_credentials.secret_string).password
   ```

4. **Parameter Group Update**: The `null_resource` with local-exec provisioner updates the parameter group. Alternatively, you can create a custom parameter group from the start and reference it directly in the RDS resource.

5. **Security Group Rules**: Ensure your application security group allows outbound traffic to the RDS security group.

This configuration follows AWS Well-Architected Framework security pillars and provides a solid foundation for a secure RDS deployment.