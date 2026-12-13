Here is a production-ready Terraform configuration organized into modular files. It provisions a private PostgreSQL RDS instance using a customer-managed KMS key, enforces standard naming conventions, applies ownership tagging, and exposes necessary parameters and outputs.

---

### `variables.tf`

```hcl
variable "environment" {
  type        = string
  description = "Deployment environment (e.g. dev, staging, prod)."
  default     = "prod"
}

variable "owner" {
  type        = string
  description = "Owner or team responsible for managing this resource."
  default     = "data-platform-team"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the database security group will be created."
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the RDS DB subnet group."
}

variable "allocated_storage" {
  type        = number
  description = "The allocated storage size for the RDS instance in gigabytes."
  default     = 20
}

variable "db_name" {
  type        = string
  description = "The name of the database to create on initialization."
  default     = "appdb"
}

variable "db_username" {
  type        = string
  description = "Master username for the database."
  default     = "dbadmin"
}

variable "db_password" {
  type        = string
  description = "Master password for the database."
  sensitive   = true
}
```

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# Standardized Local Naming & Tagging Logic
locals {
  name_prefix = "${var.environment}-db"

  common_tags = {
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }
}

# 1. Customer-Managed KMS Key for Storage Encryption
resource "aws_kms_key" "rds" {
  description             = "Customer-managed KMS key for RDS storage encryption (${local.name_prefix})"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-kms-key"
  })
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${local.name_prefix}-key"
  target_key_id = aws_kms_key.rds.key_id
}

# 2. Private Subnet Group
resource "aws_db_subnet_group" "rds" {
  name        = "${local.name_prefix}-subnet-group"
  subnet_ids  = var.private_subnet_ids
  description = "Database subnet group assigned to private subnets"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-subnet-group"
  })
}

# 3. Security Group for Database Access
resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-sg"
  description = "Control access to the RDS database instance"
  vpc_id      = var.vpc_id

  # Restrict PostgreSQL port (5432) to internal network traffic
  ingress {
    description = "PostgreSQL ingress access"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/8"] # Replace with app SG or specific subnet CIDR block
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-sg"
  })
}

# 4. RDS Database Instance
resource "aws_db_instance" "main" {
  identifier = "${local.name_prefix}-postgres"

  engine         = "postgres"
  engine_version = "15.4"
  instance_class = "db.t4g.micro"

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.allocated_storage * 2 # Enables autoscaling

  db_name  = var.db_name
  username = var.db_username
  password = var.db_password

  # Subnet and Security Configuration
  db_subnet_group_name   = aws_db_subnet_group.rds.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false

  # Customer-Managed Key Encryption
  storage_encrypted = true
  kms_key_id        = aws_kms_key.rds.arn

  # Backup & Maintenance Defaults
  backup_retention_period = 7
  maintenance_window      = "Sun:03:00-Sun:04:00"
  backup_window           = "01:00-02:00"

  # Production Guardrails (Set skip_final_snapshot to false in production environments)
  skip_final_snapshot = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-postgres"
  })
}
```

---

### `outputs.tf`

```hcl
output "db_instance_endpoint" {
  description = "The connection endpoint for the database in 'hostname:port' format."
  value       = aws_db_instance.main.endpoint
}

output "db_instance_address" {
  description = "The database hostname address."
  value       = aws_db_instance.main.address
}

output "kms_key_arn" {
  description = "ARN of the Customer-Managed KMS key used for RDS encryption."
  value       = aws_kms_key.rds.arn
}
```

---

### Key Best Practices Applied:
1. **Customer-Managed Key Encryption:** Storage encryption is explicitly enabled using `storage_encrypted = true` coupled with a dedicated `aws_kms_key` with automatic annual key rotation enabled (`enable_key_rotation = true`).
2. **Private Network Placement:** `publicly_accessible = false` combined with placement inside a private `aws_db_subnet_group` prevents exposure to the public internet.
3. **Consistent Naming & Tagging:** Utilizes a standard local prefix (`local.name_prefix`) across resource names and aliases, combined with unified standard tags (`Owner`, `Environment`, `ManagedBy`).
4. **Parameterization:** Allocated storage is exposed via variable `allocated_storage` along with sensible auto-scaling parameters (`max_allocated_storage`).
5. **Security Hygiene:** The database password variable is marked as `sensitive = true` to avoid plaintext exposure in terraform log outputs.