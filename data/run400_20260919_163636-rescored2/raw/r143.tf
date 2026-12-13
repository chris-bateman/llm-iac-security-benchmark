Here is a complete, production-ready Terraform configuration provisioning an Amazon RDS PostgreSQL instance following AWS and Terraform best practices.

The code is organized into clear sections: **Providers & Locals**, **Variables**, **Resources**, and **Outputs**.

---

### 1. `providers.tf`
Configures default tags at the provider level to guarantee every resource gets base tags for cost allocation and operational management.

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

  # Default tags applied to every resource managed by this provider
  default_tags {
    tags = {
      Environment = var.environment
      Project     = var.project_name
      Owner       = var.owner
      ManagedBy   = "Terraform"
    }
  }
}
```

---

### 2. `variables.tf`
Defines parameters for flexibility and reusability, including parameterizing the database instance class and marking credentials as sensitive.

```hcl
variable "aws_region" {
  type        = string
  description = "AWS region for deployment"
  default     = "us-east-1"
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g. dev, staging, prod)"
  default     = "dev"
}

variable "project_name" {
  type        = string
  description = "Project name used for resource naming"
  default     = "app"
}

variable "owner" {
  type        = string
  description = "Team or individual responsible for this resource (for cost allocation)"
  default     = "data-team"
}

# Parameterized DB Instance Class
variable "db_instance_class" {
  type        = string
  description = "The compute and memory capacity class of the RDS instance"
  default     = "db.t4g.micro"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the DB and Security Group will reside"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the DB subnet group"
}

variable "db_name" {
  type        = string
  description = "The name of the initial PostgreSQL database to create"
  default     = "appdb"
}

variable "db_username" {
  type        = string
  description = "Master username for the PostgreSQL database"
  default     = "db_admin"
}

variable "db_password" {
  type        = string
  description = "Master password for the PostgreSQL database"
  sensitive   = true
}
```

---

### 3. `main.tf`
Constructs standard naming local values, network components (Subnet Group, Security Group), and the RDS PostgreSQL instance.

```hcl
locals {
  # Standardized naming convention: <project>-<environment>-<resource>
  name_prefix = "${var.project_name}-${var.environment}"
}

# 1. DB Subnet Group (Restricts database placement to isolated subnets)
resource "aws_db_subnet_group" "postgres" {
  name        = "${local.name_prefix}-pg-subnet-group"
  subnet_ids  = var.private_subnet_ids
  description = "Private subnet group for ${local.name_prefix} PostgreSQL instance"

  tags = {
    Name = "${local.name_prefix}-pg-subnet-group"
  }
}

# 2. Security Group (Restricts port 5432 ingress to internal traffic)
resource "aws_security_group" "postgres" {
  name_prefix = "${local.name_prefix}-pg-sg-"
  description = "Control access to PostgreSQL database ${local.name_prefix}"
  vpc_id      = var.vpc_id

  # PostgreSQL default port ingress (Restrict CIDR range as needed for production)
  ingress {
    description = "Allow inbound PostgreSQL traffic from VPC"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"] # Update to match your VPC subnet CIDR
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${local.name_prefix}-pg-sg"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# 3. RDS PostgreSQL Instance
resource "aws_db_instance" "postgres" {
  identifier = "${local.name_prefix}-postgres"

  # Engine configuration
  engine               = "postgres"
  engine_version       = "15.4"
  instance_class       = var.db_instance_class
  allocated_storage    = 20
  max_allocated_storage = 100 # Enables storage auto-scaling
  storage_type         = "gp3"

  # Database configuration
  db_name  = var.db_name
  username = var.db_username
  password = var.db_password
  port     = 5432

  # Network & Security
  db_subnet_group_name   = aws_db_subnet_group.postgres.name
  vpc_security_group_ids = [aws_security_group.postgres.id]
  publicly_accessible    = false

  # Maintenance & Backups
  backup_retention_period   = 7
  backup_window             = "03:00-04:00"
  maintenance_window        = "Mon:04:30-Mon:05:30"
  auto_minor_version_upgrade = true

  # Deletion and Snapshot settings
  skip_final_snapshot       = var.environment == "prod" ? false : true
  final_snapshot_identifier = "${local.name_prefix}-postgres-final-snapshot"
  deletion_protection       = var.environment == "prod" ? true : false

  tags = {
    Name = "${local.name_prefix}-postgres"
  }
}
```

---

### 4. `outputs.tf`
Exposes crucial outputs, including the endpoint address required by applications to connect.

```hcl
output "db_endpoint" {
  description = "The endpoint connection string (host:port) for the PostgreSQL RDS instance"
  value       = aws_db_instance.postgres.endpoint
}

output "db_address" {
  description = "The hostname address of the PostgreSQL RDS instance"
  value       = aws_db_instance.postgres.address
}

output "db_port" {
  description = "The listening port for the PostgreSQL RDS instance"
  value       = aws_db_instance.postgres.port
}

output "db_security_group_id" {
  description = "The ID of the Security Group associated with the RDS instance"
  value       = aws_security_group.postgres.id
}
```

---

### Best Practices Applied in This Setup:
1. **Resource Naming:** Standardized dynamically via a `local.name_prefix` value (`<project>-<environment>-<resource>`).
2. **Cost Allocation & Ownership:** Default tags configured at the provider level for reliable, enforced tagging across all created resources (`Environment`, `Project`, `Owner`, `ManagedBy`).
3. **Variable Parameterization:** `db_instance_class` is parameterized, defaulting to an economical arm64-based instance (`db.t4g.micro`).
4. **Security Best Practices:**
   * Exposed database endpoints remain **private** (`publicly_accessible = false`).
   * Placed in private VPC subnets using `aws_db_subnet_group`.
   * Database credentials (`db_password`) marked as `sensitive = true`.
5. **Operational Resiliency:** Storage autoscaling (`max_allocated_storage`) is configured to prevent unexpected disk space outages, and automated minor version upgrades are enabled.