Here's a complete, production-ready Terraform configuration to provision an Amazon RDS PostgreSQL database instance.

### Prerequisites
- AWS Provider configured (via `~/.aws/credentials` or environment variables)
- Terraform v0.14+ (tested with v1.5+)
- A VPC with at least 2 public/private subnets (for Multi-AZ) or 1 subnet (for single-AZ)

---

### `main.tf`

```hcl
# Provider configuration
provider "aws" {
  region = var.aws_region
}

# Variables
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "db_name" {
  description = "The name of the database"
  type        = string
  default     = "myapp_db"
}

variable "db_instance_class" {
  description = "The instance class for the RDS instance"
  type        = string
  default     = "db.t3.micro" # Use appropriate class for production (e.g., db.t3.medium)
}

variable "allocated_storage" {
  description = "The allocated storage in GB"
  type        = number
  default     = 20
}

variable "db_username" {
  description = "The master username for the database"
  type        = string
  default     = "admin"
}

variable "db_password" {
  description = "The master password for the database"
  type        = string
  sensitive   = true
}

# Data source to get VPC details (adjust to your environment)
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# Security Group for RDS
resource "aws_security_group" "rds_sg" {
  name        = "rds-postgres-sg"
  description = "Security group for RDS PostgreSQL instance"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "PostgreSQL from within VPC"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [data.aws_vpc.default.cidr_block]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "rds-postgres-sg"
  }
}

# RDS Subnet Group (required for RDS in VPC)
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "rds-subnet-group"
  subnet_ids = data.aws_subnets.default.ids

  tags = {
    Name = "RDS Subnet Group"
  }
}

# RDS PostgreSQL Instance
resource "aws_db_instance" "postgres" {
  identifier           = "my-postgres-db"
  engine               = "postgres"
  engine_version       = "15.4" # Use latest minor version (check AWS docs)
  instance_class       = var.db_instance_class
  allocated_storage    = var.allocated_storage

  db_name              = var.db_name
  username             = var.db_username
  password             = var.db_password
  parameter_group_name = "default.postgres15"

  # Network & Availability
  db_subnet_group_name = aws_db_subnet_group.rds_subnet_group.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  publicly_accessible  = false  # Set to true only if needed (e.g., for Lambda in same region but different VPC)

  # Multi-AZ for high availability (recommended for production)
  multi_az             = true

  # Storage
  storage_type         = "gp3"
  storage_encrypted    = true
  kms_key_id           = "alias/aws/rds" # Use default RDS KMS key (or specify custom key ARN)

  # Backup & Maintenance
  backup_retention_period = 7
  backup_window          = "03:00-04:00"
  maintenance_window     = "Mon:04:00-Mon:05:00"

  # Performance Insights (optional, recommended for production)
  performance_insights_enabled = true

  # Deletion Protection (prevent accidental deletion)
  deletion_protection = true

  # Skip final snapshot on deletion? (Set to false for production)
  skip_final_snapshot = false
  # final_snapshot_identifier = "my-postgres-db-final-snapshot" # Optional: set manually if skip_final_snapshot = false

  # Auto Minor Version Upgrade
  auto_minor_version_upgrade = true

  # Tags
  tags = {
    Name        = "my-postgres-db"
    Environment = "production"
  }
}

# Output DB connection details (use cautiously in production)
output "db_endpoint" {
  description = "The endpoint of the RDS instance"
  value       = aws_db_instance.postgres.endpoint
}

output "db_security_group_id" {
  description = "The ID of the RDS security group"
  value       = aws_security_group.rds_sg.id
}
```

---

### `variables.tf` (optional, if you want explicit variable definitions)

```hcl
variable "db_password" {
  description = "The master password for the database"
  type        = string
  sensitive   = true
}
```

---

### `terraform.tfvars` (example - **DO NOT commit to version control**)

```hcl
db_password = "SuperSecretPassword123!"
```

---

### How to deploy

1. Initialize Terraform:
   ```bash
   terraform init
   ```

2. Validate configuration:
   ```bash
   terraform validate
   ```

3. Plan deployment:
   ```bash
   terraform plan -var="db_password=your_secure_password"
   ```

4. Apply:
   ```bash
   terraform apply -var="db_password=your_secure_password"
   ```

---

### Security & Best Practices

- ✅ **Never hardcode secrets** — use `terraform.tfvars` (ignored in `.gitignore`) or AWS Secrets Manager.
- ✅ **Enable encryption** (`storage_encrypted = true`) and use KMS keys.
- ✅ **Use Multi-AZ** for production resilience.
- ✅ **Set `deletion_protection = true`** to prevent accidental deletion.
- ✅ **Avoid `publicly_accessible = true`** unless absolutely necessary.
- ✅ **Rotate credentials** using AWS Secrets Manager integration.
- ✅ **Use `aws_db_parameter_group`** for custom PostgreSQL settings (e.g., `log_min_duration_statement`).

---

### Notes

- For production, consider using **AWS Secrets Manager** to manage the database password instead of passing it directly.
- To connect to the database, use the `endpoint` output (e.g., `psql -h <endpoint> -U admin -d myapp_db`).
- Ensure your security group allows inbound traffic from your application (e.g., EC2, Lambda, or ECS tasks).

Let me know if you'd like to add **read replicas**, **RDS Proxy**, or **Terraform modules** for reusability!