Here is a complete, modular, and secure Terraform configuration to provision an AWS RDS PostgreSQL instance.

This setup includes:
* **Security Group** allowing PostgreSQL traffic (port 5432).
* **DB Subnet Group** to place the RDS instance in your existing VPC subnets.
* **Random Password Generator** so passwords are not hardcoded.
* **AWS RDS Instance** configured with modern defaults (PostgreSQL 15, encrypted storage, storage autoscaling).

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.3.0"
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

provider "aws" {
  region = var.aws_region
}

# 1. Random password generator for the DB admin password
resource "random_password" "db_password" {
  length           = 16
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# 2. Security Group for RDS
resource "aws_security_group" "rds_sg" {
  name        = "${var.db_name}-rds-sg"
  description = "Security group for ${var.db_name} PostgreSQL RDS"
  vpc_id      = var.vpc_id

  ingress {
    description = "PostgreSQL traffic from allowed CIDRs"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.db_name}-rds-sg"
  }
}

# 3. DB Subnet Group
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "${var.db_name}-subnet-group"
  subnet_ids = var.subnet_ids

  tags = {
    Name = "${var.db_name}-subnet-group"
  }
}

# 4. RDS PostgreSQL Instance
resource "aws_db_instance" "postgres" {
  identifier        = "${var.db_name}-db"
  engine            = "postgres"
  engine_version    = "15.4" # Specify your preferred PostgreSQL version
  instance_class    = var.db_instance_class
  allocated_storage = 20
  
  # Storage Autoscaling
  max_allocated_storage = 100

  db_name  = var.db_name
  username = var.db_username
  password = random_password.db_password.result

  db_subnet_group_name   = aws_db_subnet_group.rds_subnet_group.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]

  # Security & Storage Defaults
  publicly_accessible = false
  storage_encrypted   = true

  # Backup & Maintenance
  backup_retention_period = 7
  maintenance_window      = "Mon:03:00-Mon:04:00"
  backup_window           = "01:00-02:00"
  auto_minor_version_upgrade = true

  # Set to true to delete quickly during testing; set to false for production
  skip_final_snapshot = true 

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region"
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Deployment environment (dev, staging, prod)"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the RDS instance will be deployed"
}

variable "subnet_ids" {
  type        = list(string)
  description = "List of VPC Subnet IDs for the DB Subnet Group (minimum 2 in different AZs)"
}

variable "allowed_cidr_blocks" {
  type        = list(string)
  default     = ["10.0.0.0/16"] # Adjust according to your VPC internal CIDR
  description = "CIDR blocks allowed to connect to the DB (e.g., App Subnets)"
}

variable "db_name" {
  type        = string
  default     = "appdb"
  description = "Name of the default database to create"
}

variable "db_username" {
  type        = string
  default     = "postgres_admin"
  description = "Master username for PostgreSQL"
}

variable "db_instance_class" {
  type        = string
  default     = "db.t4g.micro" # Cost-effective instance for testing/dev
  description = "RDS instance class"
}
```

---

### `outputs.tf`

```hcl
output "rds_endpoint" {
  value       = aws_db_instance.postgres.endpoint
  description = "The connection endpoint for the RDS instance"
}

output "rds_database_name" {
  value       = aws_db_instance.postgres.db_name
  description = "The database name"
}

output "rds_username" {
  value       = aws_db_instance.postgres.username
  description = "The database master username"
}

output "rds_password" {
  value       = random_password.db_password.result
  sensitive   = true
  description = "The database master password (marked sensitive)"
}
```

---

### How to Use

1. **Initialize Terraform:**
   ```bash
   terraform init
   ```

2. **Create a `terraform.tfvars` file** (to pass your existing network IDs):
   ```hcl
   vpc_id     = "vpc-0123456789abcdef0"
   subnet_ids = ["subnet-0123456789abcdef0", "subnet-abcdef0123456789a"]
   allowed_cidr_blocks = ["10.0.0.0/16"]
   ```

3. **Plan and Apply:**
   ```bash
   terraform plan
   terraform apply
   ```

4. **Retrieve the generated password:**
   Because the password output is marked `sensitive`, view it by running:
   ```bash
   terraform output -raw rds_password
   ```