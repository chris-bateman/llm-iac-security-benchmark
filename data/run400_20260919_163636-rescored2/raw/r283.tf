Here’s a complete Terraform example that creates:

- a **customer-managed KMS key**
- an **RDS subnet group using private subnets**
- a **PostgreSQL RDS instance** in that private subnet group
- encryption at rest using your CMK

```hcl
#######################################
# main.tf
#######################################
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

# Customer-managed KMS key for RDS encryption
resource "aws_kms_key" "rds" {
  description             = "CMK for encrypting RDS storage"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "${var.name_prefix}-rds-kms-key"
  }
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.name_prefix}-rds"
  target_key_id = aws_kms_key.rds.key_id
}

# DB subnet group using private subnets
resource "aws_db_subnet_group" "private" {
  name       = "${var.name_prefix}-db-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = {
    Name = "${var.name_prefix}-db-subnet-group"
  }
}

# Security group for RDS
resource "aws_security_group" "rds" {
  name        = "${var.name_prefix}-rds-sg"
  description = "Allow DB access from private CIDR ranges"
  vpc_id      = var.vpc_id

  tags = {
    Name = "${var.name_prefix}-rds-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "postgres_ingress" {
  for_each          = toset(var.allowed_cidr_blocks)
  security_group_id = aws_security_group.rds.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  description       = "Postgres access"
}

resource "aws_vpc_security_group_egress_rule" "all_egress" {
  security_group_id = aws_security_group.rds.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# Private, encrypted RDS instance
resource "aws_db_instance" "this" {
  identifier     = "${var.name_prefix}-postgres"
  engine         = "postgres"
  engine_version = "16.3"
  instance_class = var.db_instance_class

  allocated_storage     = 20
  max_allocated_storage = 100
  storage_type          = "gp3"

  db_name  = var.db_name
  username = var.db_username

  # Let AWS manage/store the master password in Secrets Manager
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.rds.arn

  # Encryption at rest with customer-managed KMS key
  storage_encrypted = true
  kms_key_id        = aws_kms_key.rds.arn

  db_subnet_group_name   = aws_db_subnet_group.private.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false

  backup_retention_period = 7
  deletion_protection     = true
  skip_final_snapshot     = true

  tags = {
    Name = "${var.name_prefix}-postgres"
  }
}
```

```hcl
#######################################
# variables.tf
#######################################
variable "aws_region" {
  type        = string
  description = "AWS region"
}

variable "name_prefix" {
  type        = string
  description = "Prefix for resource names"
  default     = "app"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where RDS will be deployed"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for the DB subnet group"
}

variable "allowed_cidr_blocks" {
  type        = list(string)
  description = "CIDR blocks allowed to connect to RDS on 5432"
}

variable "db_name" {
  type        = string
  description = "Initial database name"
  default     = "appdb"
}

variable "db_username" {
  type        = string
  description = "Master username"
  default     = "appadmin"
}

variable "db_instance_class" {
  type        = string
  description = "RDS instance class"
  default     = "db.t4g.micro"
}
```

```hcl
#######################################
# terraform.tfvars (example)
#######################################
aws_region         = "us-east-1"
name_prefix        = "myapp"
vpc_id             = "vpc-0123456789abcdef0"
private_subnet_ids = ["subnet-aaaa1111", "subnet-bbbb2222"]
allowed_cidr_blocks = ["10.0.0.0/16"]

db_name          = "myappdb"
db_username      = "myappadmin"
db_instance_class = "db.t4g.micro"
```

If you want, I can also provide a version that uses **existing security groups** (instead of CIDR ingress) or turns this into a reusable **Terraform module**.