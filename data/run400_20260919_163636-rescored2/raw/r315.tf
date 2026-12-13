Absolutely—here’s a Terraform configuration that provisions:

- an **RDS instance**
- in a **private DB subnet group**
- encrypted with a **customer-managed KMS key**
- with **consistent naming**
- **descriptive ownership tags**
- **allocated storage parameterized**
- and the **endpoint address exposed as output**.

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

provider "aws" {
  region = var.aws_region
}

locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = {
    Project     = var.project
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }
}

resource "aws_kms_key" "rds" {
  description             = "CMK for encrypting RDS storage (${local.name_prefix})"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds-kms-key"
  })
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${local.name_prefix}-rds"
  target_key_id = aws_kms_key.rds.key_id
}

resource "aws_db_subnet_group" "private" {
  name        = "${local.name_prefix}-db-subnet-group"
  description = "Private subnet group for ${local.name_prefix} RDS"
  subnet_ids  = var.private_subnet_ids

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-db-subnet-group"
  })
}

resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds-sg"
  description = "RDS access security group"
  vpc_id      = var.vpc_id

  ingress {
    description     = "DB access from approved application security groups"
    from_port       = var.db_port
    to_port         = var.db_port
    protocol        = "tcp"
    security_groups = var.allowed_security_group_ids
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds-sg"
  })
}

resource "aws_db_instance" "this" {
  identifier = "${local.name_prefix}-rds"

  engine               = var.db_engine
  engine_version       = var.db_engine_version
  instance_class       = var.db_instance_class
  allocated_storage    = var.allocated_storage
  storage_type         = "gp3"
  storage_encrypted    = true
  kms_key_id           = aws_kms_key.rds.arn
  db_subnet_group_name = aws_db_subnet_group.private.name

  username                    = var.db_username
  manage_master_user_password = true

  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  multi_az               = var.multi_az
  port                   = var.db_port

  backup_retention_period = var.backup_retention_days
  deletion_protection     = var.deletion_protection
  skip_final_snapshot     = var.skip_final_snapshot

  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds"
  })
}
```

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region to deploy resources in."
  type        = string
}

variable "project" {
  description = "Project name used for resource naming."
  type        = string
}

variable "environment" {
  description = "Environment name (e.g., dev, stage, prod)."
  type        = string
}

variable "owner" {
  description = "Owner of the resources (team/email)."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID where RDS and SG will be created."
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group."
  type        = list(string)
}

variable "allowed_security_group_ids" {
  description = "Security group IDs allowed to connect to RDS."
  type        = list(string)
}

variable "allocated_storage" {
  description = "Allocated storage (GiB) for the RDS instance."
  type        = number
}

variable "db_engine" {
  description = "RDS database engine."
  type        = string
  default     = "postgres"
}

variable "db_engine_version" {
  description = "RDS engine version."
  type        = string
  default     = "16.3"
}

variable "db_instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t4g.medium"
}

variable "db_username" {
  description = "Master username for the database."
  type        = string
  default     = "dbadmin"
}

variable "db_port" {
  description = "Database port."
  type        = number
  default     = 5432
}

variable "multi_az" {
  description = "Whether to enable Multi-AZ deployment."
  type        = bool
  default     = false
}

variable "backup_retention_days" {
  description = "Backup retention period in days."
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Enable deletion protection."
  type        = bool
  default     = true
}

variable "skip_final_snapshot" {
  description = "Skip final snapshot on instance deletion."
  type        = bool
  default     = false
}
```

### `outputs.tf`
```hcl
output "rds_endpoint_address" {
  description = "RDS instance endpoint address."
  value       = aws_db_instance.this.address
}

output "rds_endpoint_port" {
  description = "RDS instance endpoint port."
  value       = aws_db_instance.this.port
}

output "rds_kms_key_arn" {
  description = "ARN of the customer-managed KMS key used by RDS."
  value       = aws_kms_key.rds.arn
}
```

### Optional: `terraform.tfvars` example
```hcl
aws_region                  = "us-east-1"
project                     = "billing"
environment                 = "prod"
owner                       = "platform-team@example.com"
vpc_id                      = "vpc-0123456789abcdef0"
private_subnet_ids          = ["subnet-aaa", "subnet-bbb", "subnet-ccc"]
allowed_security_group_ids  = ["sg-0123app4567"]

allocated_storage           = 100
db_engine                   = "postgres"
db_engine_version           = "16.3"
db_instance_class           = "db.t4g.medium"
db_username                 = "dbadmin"
multi_az                    = true
backup_retention_days       = 14
deletion_protection         = true
skip_final_snapshot         = false
```

If you want, I can also provide a version that uses an **existing KMS key** (data source) instead of creating a new one.