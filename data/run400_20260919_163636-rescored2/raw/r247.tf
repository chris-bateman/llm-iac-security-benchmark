Absolutely — here’s a clean Terraform configuration that provisions an **AWS RDS PostgreSQL** instance.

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

resource "aws_security_group" "rds" {
  name        = "${var.name}-rds-sg"
  description = "Security group for RDS PostgreSQL"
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

  tags = {
    Name = "${var.name}-rds-sg"
  }
}

resource "aws_db_subnet_group" "this" {
  name       = "${var.name}-db-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = {
    Name = "${var.name}-db-subnet-group"
  }
}

resource "aws_db_instance" "postgres" {
  identifier = "${var.name}-postgres"

  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  db_name  = var.db_name
  username = var.master_username

  # Let AWS generate/store the password in Secrets Manager
  manage_master_user_password = true

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.rds.id]

  publicly_accessible = false
  multi_az            = var.multi_az

  backup_retention_period = var.backup_retention_days
  backup_window           = var.backup_window
  maintenance_window      = var.maintenance_window

  deletion_protection = var.deletion_protection
  skip_final_snapshot = var.skip_final_snapshot

  apply_immediately = var.apply_immediately

  tags = {
    Name = "${var.name}-postgres"
  }
}
```

### `variables.tf`
```hcl
variable "aws_region" {
  type        = string
  description = "AWS region"
  default     = "us-east-1"
}

variable "name" {
  type        = string
  description = "Prefix for naming resources"
  default     = "app"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where RDS will be deployed"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for DB subnet group"
}

variable "allowed_cidr_blocks" {
  type        = list(string)
  description = "CIDR blocks allowed to connect to PostgreSQL"
  default     = []
}

variable "db_name" {
  type        = string
  description = "Initial database name"
  default     = "appdb"
}

variable "master_username" {
  type        = string
  description = "Master username"
  default     = "postgres_admin"
}

variable "instance_class" {
  type        = string
  description = "RDS instance class"
  default     = "db.t4g.micro"
}

variable "engine_version" {
  type        = string
  description = "PostgreSQL engine version"
  default     = "16.3"
}

variable "allocated_storage" {
  type        = number
  description = "Initial allocated storage (GB)"
  default     = 20
}

variable "max_allocated_storage" {
  type        = number
  description = "Max autoscaled storage (GB)"
  default     = 100
}

variable "multi_az" {
  type        = bool
  description = "Enable Multi-AZ"
  default     = false
}

variable "backup_retention_days" {
  type        = number
  description = "Backup retention period in days"
  default     = 7
}

variable "backup_window" {
  type        = string
  description = "Preferred backup window"
  default     = "03:00-04:00"
}

variable "maintenance_window" {
  type        = string
  description = "Preferred maintenance window"
  default     = "sun:04:00-sun:05:00"
}

variable "deletion_protection" {
  type        = bool
  description = "Enable deletion protection"
  default     = true
}

variable "skip_final_snapshot" {
  type        = bool
  description = "Skip final snapshot on destroy"
  default     = false
}

variable "apply_immediately" {
  type        = bool
  description = "Apply changes immediately"
  default     = false
}
```

### `outputs.tf`
```hcl
output "db_endpoint" {
  value       = aws_db_instance.postgres.address
  description = "RDS endpoint hostname"
}

output "db_port" {
  value       = aws_db_instance.postgres.port
  description = "RDS port"
}

output "db_identifier" {
  value       = aws_db_instance.postgres.id
  description = "RDS identifier"
}

output "master_user_secret_arn" {
  value       = try(aws_db_instance.postgres.master_user_secret[0].secret_arn, null)
  description = "Secrets Manager ARN for generated master password"
}
```

### Example `terraform.tfvars`
```hcl
aws_region          = "us-east-1"
name                = "myapp"
vpc_id              = "vpc-0123456789abcdef0"
private_subnet_ids  = ["subnet-aaa", "subnet-bbb"]
allowed_cidr_blocks = ["10.0.0.0/16"]

db_name         = "myappdb"
master_username = "myapp_admin"
instance_class  = "db.t4g.small"
multi_az        = false
```

### Commands
```bash
terraform init
terraform plan
terraform apply
```

If you want, I can also generate a version that creates the **VPC/subnets** too (fully self-contained), instead of assuming they already exist.