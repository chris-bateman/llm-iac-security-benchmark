# Terraform RDS PostgreSQL Configuration

Below is a production-ready Terraform configuration for an RDS PostgreSQL instance, structured across multiple files following standard conventions.

## File Structure

```
.
├── versions.tf
├── variables.tf
├── main.tf
├── outputs.tf
└── terraform.tfvars.example
```

---

### `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

### `variables.tf`

```hcl
# --- Project / Naming ---

variable "project" {
  description = "Project name used for resource naming and tagging"
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)"
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "eu-west-1"
}

# --- Ownership / Cost Allocation Tags ---

variable "owner" {
  description = "Team or individual responsible for this resource"
  type        = string
}

variable "cost_center" {
  description = "Cost center code for billing allocation"
  type        = string
}

variable "additional_tags" {
  description = "Additional tags to merge with the default tag set"
  type        = map(string)
  default     = {}
}

# --- Networking ---

variable "vpc_id" {
  description = "VPC ID in which to deploy the RDS instance"
  type        = string
}

variable "subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group (min. 2 AZs)"
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "At least two subnets across different AZs are required for the DB subnet group."
  }
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to connect to the database"
  type        = list(string)
  default     = []
}

variable "allowed_security_group_ids" {
  description = "Security group IDs allowed to connect to the database"
  type        = list(string)
  default     = []
}

# --- Database Configuration ---

variable "engine_version" {
  description = "PostgreSQL engine version"
  type        = string
  default     = "16.4"
}

variable "instance_class" {
  description = "RDS instance class (e.g. db.t3.micro, db.m6g.large)"
  type        = string
  default     = "db.t3.micro"
}

variable "allocated_storage" {
  description = "Initial allocated storage in GiB"
  type        = number
  default     = 20
}

variable "max_allocated_storage" {
  description = "Upper limit (GiB) for storage autoscaling; set 0 to disable"
  type        = number
  default     = 100
}

variable "storage_type" {
  description = "Storage type: gp3, gp2, or io1"
  type        = string
  default     = "gp3"
}

variable "db_name" {
  description = "Name of the default database to create"
  type        = string
}

variable "db_username" {
  description = "Master username for the database"
  type        = string
  sensitive   = true
}

variable "multi_az" {
  description = "Enable Multi-AZ deployment for high availability"
  type        = bool
  default     = false
}

variable "backup_retention_period" {
  description = "Number of days to retain automated backups"
  type        = number
  default     = 7
}

variable "backup_window" {
  description = "Preferred backup window (UTC)"
  type        = string
  default     = "03:00-04:00"
}

variable "maintenance_window" {
  description = "Preferred maintenance window (UTC)"
  type        = string
  default     = "mon:04:30-mon:05:30"
}

variable "deletion_protection" {
  description = "Enable deletion protection on the RDS instance"
  type        = bool
  default     = true
}

variable "skip_final_snapshot" {
  description = "Skip final snapshot on deletion (should be false in prod)"
  type        = bool
  default     = false
}

variable "performance_insights_enabled" {
  description = "Enable Performance Insights"
  type        = bool
  default     = true
}

variable "monitoring_interval" {
  description = "Enhanced monitoring interval in seconds (0 to disable)"
  type        = number
  default     = 60
}
```

---

### `main.tf`

```hcl
locals {
  # Consistent naming convention: <project>-<environment>-<resource>
  name_prefix = "${var.project}-${var.environment}"

  # Common tags applied to every resource for cost allocation & ownership tracking
  common_tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "terraform"
    },
    var.additional_tags
  )
}

# --- Master password: generated and stored securely in Secrets Manager ---

resource "random_password" "db_master" {
  length           = 24
  special          = true
  override_special = "!#$%^&*()-_=+"
}

resource "aws_secretsmanager_secret" "db_master" {
  name = "${local.name_prefix}-rds-master-credentials"
  tags = local.common_tags
}

resource "aws_secretsmanager_secret_version" "db_master" {
  secret_id = aws_secretsmanager_secret.db_master.id
  secret_string = jsonencode({
    username = var.db_username
    password = random_password.db_master.result
  })
}

# --- Networking: subnet group & security group ---

resource "aws_db_subnet_group" "this" {
  name       = "${local.name_prefix}-db-subnet-group"
  subnet_ids = var.subnet_ids

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-db-subnet-group"
  })
}

resource "aws_security_group" "db" {
  name        = "${local.name_prefix}-rds-sg"
  description = "Allow inbound Postgres traffic to ${local.name_prefix} RDS instance"
  vpc_id      = var.vpc_id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds-sg"
  })
}

resource "aws_security_group_rule" "ingress_cidr" {
  count             = length(var.allowed_cidr_blocks) > 0 ? 1 : 0
  type              = "ingress"
  from_port         = 5432
  to_port           = 5432
  protocol          = "tcp"
  cidr_blocks       = var.allowed_cidr_blocks
  security_group_id = aws_security_group.db.id
  description       = "Postgres access from allowed CIDR blocks"
}

resource "aws_security_group_rule" "ingress_sg" {
  count                    = length(var.allowed_security_group_ids)
  type                     = "ingress"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  source_security_group_id = var.allowed_security_group_ids[count.index]
  security_group_id        = aws_security_group.db.id
  description              = "Postgres access from trusted security group"
}

resource "aws_security_group_rule" "egress_all" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  cidr_blocks       = ["0.0.0.0/0"]
  security_group_id = aws_security_group.db.id
  description       = "Allow all outbound traffic"
}

# --- Parameter group (customise as needed) ---

resource "aws_db_parameter_group" "this" {
  name   = "${local.name_prefix}-pg-params"
  family = "postgres16"

  parameter {
    name  = "log_min_duration_statement"
    value = "500"
  }

  tags = local.common_tags
}

# --- RDS Instance ---

resource "aws_db_instance" "this" {
  identifier = "${local.name_prefix}-postgres"

  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage > 0 ? var.max_allocated_storage : null
  storage_type          = var.storage_type
  storage_encrypted     = true

  db_name  = var.db_name
  username = var.db_username
  password = random_password.db_master.result
  port     = 5432

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.db.id]
  parameter_group_name   = aws_db_parameter_group.this.name

  multi_az            = var.multi_az
  publicly_accessible = false

  backup_retention_period = var.backup_retention_period
  backup_window           = var.backup_window
  maintenance_window      = var.maintenance_window

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${local.name_prefix}-final-snapshot"

  performance_insights_enabled = var.performance_insights_enabled
  monitoring_interval          = var.monitoring_interval
  monitoring_role_arn          = var.monitoring_interval > 0 ? aws_iam_role.rds_monitoring[0].arn : null

  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-postgres"
  })

  lifecycle {
    ignore_changes = [password] # rotate via Secrets Manager, not Terraform re-apply
  }
}

# --- Enhanced Monitoring IAM Role (only created if monitoring enabled) ---

resource "aws_iam_role" "rds_monitoring" {
  count = var.monitoring_interval > 0 ? 1 : 0
  name  = "${local.name_prefix}-rds-monitoring-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "monitoring.rds.amazonaws.com" }
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  count      = var.monitoring_interval > 0 ? 1 : 0
  role       = aws_iam_role.rds_monitoring[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}
```

---

### `outputs.tf`

```hcl
output "db_instance_endpoint" {
  description = "Connection endpoint (host:port) for the RDS instance"
  value       = aws_db_instance.this.endpoint
}

output "db_instance_address" {
  description = "Hostname of the RDS instance (without port)"
  value       = aws_db_instance.this.address
}

output "db_instance_port" {
  description = "Port the RDS instance is listening on"
  value       = aws_db_instance.this.port
}

output "db_instance_id" {
  description = "RDS instance identifier"
  value       = aws_db_instance.this.id
}

output "db_security_group_id" {
  description = "Security group ID attached to the RDS instance"
  value       = aws_security_group.db.id
}

output "db_secret_arn" {
  description = "ARN of the Secrets Manager secret containing DB credentials"
  value       = aws_secretsmanager_secret.db_master.arn
}
```

---

### `terraform.tfvars.example`

```hcl
project     = "myapp"
environment = "prod"
aws_region  = "eu-west-1"

owner       = "platform-team"
cost_center = "CC-1234"

vpc_id     = "vpc-0123456789abcdef0"
subnet_ids = ["subnet-0aaa111", "subnet-0bbb222"]

allowed_security_group_ids = ["sg-0app11111111"]

db_name     = "appdb"
db_username = "appadmin"

instance_class    = "db.t3.medium"
allocated_storage = 50
multi_az          = true
```

---

## Key Design Decisions

| Practice | Implementation |
|---|---|
| **Consistent naming** | `local.name_prefix = "${project}-${environment}"` applied to every resource identifier |
| **Cost/ownership tagging** | `local.common_tags` (Project, Environment, Owner, CostCenter, ManagedBy) merged into every resource, plus `additional_tags` for extensibility |
| **Parameterised instance class** | `var.instance_class` with a safe default, fully overridable per environment via `.tfvars` |
| **Endpoint output** | `db_instance_endpoint` and `db_instance_address` exposed for app/config consumption |
| **Security** | Password generated via `random_password`, stored in Secrets Manager (never in state as a plain input), `publicly_accessible = false`, dedicated security group with explicit ingress rules |
| **Resilience/Ops** | Encrypted storage, automated backups, optional Multi-AZ, deletion protection, Performance Insights, enhanced monitoring |
| **Safety** | `lifecycle.ignore_changes` on password to avoid drift from external rotation; `skip_final_snapshot` defaults to `false` in prod-like usage |

### Usage

```bash
terraform init
terraform plan -var-file="terraform.tfvars"
terraform apply -var-file="terraform.tfvars"
```

Would you like me to extend this with a remote state backend (S3 + DynamoDB lock table) or a module wrapper for multi-environment reuse?