Here is a complete Terraform configuration that provisions an Amazon RDS (PostgreSQL) instance inside a private subnet group, encrypted using a Customer Managed KMS Key (CMK).

### File Structure
* `main.tf`: Core infrastructure logic (KMS key, Subnet group, Security group, RDS instance).
* `variables.tf`: Input variables.
* `outputs.tf`: Output attributes.

---

### 1. `main.tf`

```hcl
terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# ------------------------------------------------------------------------------
# 1. CUSTOMER MANAGED KMS KEY (CMK)
# ------------------------------------------------------------------------------
resource "aws_kms_key" "rds" {
  description             = "Customer Managed Key for RDS Storage Encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name        = "${var.environment}-rds-kms-key"
    Environment = var.environment
  }
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.environment}-rds-key"
  target_key_id = aws_kms_key.rds.key_id
}

# ------------------------------------------------------------------------------
# 2. DB SUBNET GROUP (Restricted to Private Subnets)
# ------------------------------------------------------------------------------
resource "aws_db_subnet_group" "private" {
  name        = "${var.environment}-rds-private-subnet-group"
  subnet_ids  = var.private_subnet_ids

  tags = {
    Name        = "${var.environment}-rds-subnet-group"
    Environment = var.environment
  }
}

# ------------------------------------------------------------------------------
# 3. SECURITY GROUP FOR RDS
# ------------------------------------------------------------------------------
resource "aws_security_group" "rds" {
  name        = "${var.environment}-rds-sg"
  description = "Control network access to the RDS instance"
  vpc_id      = var.vpc_id

  # Allow inbound traffic on PostgreSQL port from the VPC CIDR
  ingress {
    description = "Allow inbound DB access from within VPC"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.environment}-rds-sg"
    Environment = var.environment
  }
}

# ------------------------------------------------------------------------------
# 4. RDS DB INSTANCE
# ------------------------------------------------------------------------------
resource "aws_db_instance" "default" {
  identifier           = "${var.environment}-db-instance"
  allocated_storage    = 20
  max_allocated_storage = 100
  storage_type         = "gp3"

  engine               = "postgres"
  engine_version       = "15.4"
  instance_class       = "db.t3.micro"

  db_name              = var.db_name
  username             = var.db_username
  password             = var.db_password
  port                 = 5432

  # Network & Access Control
  db_subnet_group_name   = aws_db_subnet_group.private.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false # Ensures it is strictly private

  # KMS Encryption Configuration
  storage_encrypted = true
  kms_key_id        = aws_kms_key.rds.arn

  # Backup & Maintenance Settings
  backup_retention_period = 7
  maintenance_window      = "Mon:00:00-Mon:03:00"
  backup_window           = "03:00-06:00"
  
  # Protection flags
  skip_final_snapshot     = true # Set to 'false' for Production
  deletion_protection     = false # Set to 'true' for Production

  tags = {
    Name        = "${var.environment}-rds-instance"
    Environment = var.environment
  }
}
```

---

### 2. `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region"
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Environment name (dev/staging/prod)"
}

variable "vpc_id" {
  type        = string
  description = "The ID of the existing VPC"
}

variable "vpc_cidr" {
  type        = string
  description = "The CIDR block of the VPC (used to allow inbound DB access)"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the RDS DB Subnet Group (minimum of 2 in different AZs)"
}

variable "db_name" {
  type        = string
  default     = "appdb"
  description = "Name of the initial database to create"
}

variable "db_username" {
  type        = string
  default     = "dbadmin"
  description = "Master database username"
}

variable "db_password" {
  type        = string
  sensitive   = true
  description = "Master database password"
}
```

---

### 3. `outputs.tf`

```hcl
output "rds_endpoint" {
  description = "The connection endpoint for the RDS instance"
  value       = aws_db_instance.default.endpoint
}

output "rds_kms_key_arn" {
  description = "ARN of the Customer Managed KMS Key encrypting the RDS instance"
  value       = aws_kms_key.rds.arn
}

output "rds_security_group_id" {
  description = "ID of the security group attached to the RDS instance"
  value       = aws_security_group.rds.id
}
```

---

### Key Security & Configuration Highlights:

1. **Customer Managed KMS Key (`aws_kms_key`)**: 
   * Provides full control over key rotation (`enable_key_rotation = true`) and permissions.
   * Attached directly via `kms_key_id = aws_kms_key.rds.arn`.
2. **Private Placement**:
   * `publicly_accessible = false` prevents any public IP assignment.
   * Placed in `aws_db_subnet_group`, which mandates at least two private subnets across different Availability Zones (AZs).
3. **Security Group Isolation**:
   * Only accepts connections on port `5432` originating from inside the VPC network boundary (`var.vpc_cidr`).