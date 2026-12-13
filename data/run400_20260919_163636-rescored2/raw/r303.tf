Great request. Below is a clean, production-leaning Terraform configuration for an **AWS RDS PostgreSQL** instance with:

- consistent naming via `locals`
- mandatory cost/owner tagging
- `instance_class` parameterized as an input variable
- endpoint exposed as an output

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}
```

---

### `provider.tf`
```hcl
provider "aws" {
  region = var.aws_region
}
```

---

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project or application name"
  type        = string
}

variable "environment" {
  description = "Environment name (e.g. dev, stage, prod)"
  type        = string
}

variable "owner" {
  description = "Team or person responsible for this resource"
  type        = string
}

variable "cost_center" {
  description = "Cost allocation tag value"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID where RDS will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "Private subnet IDs for DB subnet group"
  type        = list(string)
}

variable "allowed_cidr_blocks" {
  description = "CIDR ranges allowed to connect to PostgreSQL (5432)"
  type        = list(string)
}

variable "instance_class" {
  description = "RDS instance class (parameterized as requested)"
  type        = string
  default     = "db.t4g.micro"
}

variable "engine_version" {
  description = "PostgreSQL engine version"
  type        = string
  default     = "16.3"
}

variable "db_name" {
  description = "Initial database name"
  type        = string
  default     = "appdb"
}

variable "master_username" {
  description = "Master username for the database"
  type        = string
  default     = "dbadmin"
}

variable "allocated_storage" {
  description = "Initial storage size in GiB"
  type        = number
  default     = 20
}

variable "max_allocated_storage" {
  description = "Maximum autoscaled storage in GiB"
  type        = number
  default     = 100
}

variable "backup_retention_period" {
  description = "Number of days to retain backups"
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Protect DB from accidental deletion"
  type        = bool
  default     = true
}

variable "additional_tags" {
  description = "Optional additional tags"
  type        = map(string)
  default     = {}
}
```

---

### `main.tf`
```hcl
locals {
  # Keep naming consistent and deterministic
  name_prefix = lower("${var.project}-${var.environment}")

  common_tags = merge(
    {
      Name        = "${local.name_prefix}-postgres"
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
      Service     = "RDS"
    },
    var.additional_tags
  )
}

resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds-sg"
  description = "Security group for PostgreSQL RDS"
  vpc_id      = var.vpc_id

  ingress {
    description = "PostgreSQL access"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = local.common_tags
}

resource "aws_db_subnet_group" "this" {
  name       = "${local.name_prefix}-rds-subnet-group"
  subnet_ids = var.private_subnet_ids
  tags       = local.common_tags
}

resource "aws_db_instance" "postgres" {
  identifier = "${local.name_prefix}-postgres"

  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  db_name  = var.db_name
  username = var.master_username

  # Best practice: let AWS manage master password in Secrets Manager
  manage_master_user_password = true

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_encrypted     = true

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false

  backup_retention_period = var.backup_retention_period
  backup_window           = "03:00-04:00"
  maintenance_window      = "Mon:04:00-Mon:05:00"

  auto_minor_version_upgrade = true
  deletion_protection        = var.deletion_protection
  copy_tags_to_snapshot      = true

  # In many teams this is false in prod to avoid surprise restarts
  apply_immediately = false

  # Keep this explicit for clarity
  skip_final_snapshot = false
  final_snapshot_identifier = "${local.name_prefix}-postgres-final"

  tags = local.common_tags
}
```

---

### `outputs.tf`
```hcl
output "rds_endpoint" {
  description = "RDS PostgreSQL endpoint address"
  value       = aws_db_instance.postgres.address
}

output "rds_port" {
  description = "RDS PostgreSQL port"
  value       = aws_db_instance.postgres.port
}

output "rds_master_secret_arn" {
  description = "Secrets Manager ARN for managed master password"
  value       = aws_db_instance.postgres.master_user_secret[0].secret_arn
}
```

---

If you want, I can also provide a `terraform.tfvars` example and a **module version** of this so you can reuse it across environments cleanly.