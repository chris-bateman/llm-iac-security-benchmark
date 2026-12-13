Below is a modular Terraform configuration for an RDS instance deployed into private subnets, encrypted with a customer-managed KMS key, following common best practices (consistent naming via locals, ownership tags, parameterised storage, secrets management, and explicit outputs).

## File structure
```
.
├── versions.tf
├── variables.tf
├── locals.tf
├── kms.tf
├── network.tf
├── secrets.tf
├── rds.tf
└── outputs.tf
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
variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "eu-west-1"
}

variable "project_name" {
  description = "Short name of the project, used as a naming prefix"
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)"
  type        = string
}

variable "owner" {
  description = "Team or individual responsible for this resource (used for tagging)"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID in which to deploy the RDS instance"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group"
  type        = list(string)
}

variable "allowed_security_group_ids" {
  description = "Security group IDs permitted to connect to the database"
  type        = list(string)
  default     = []
}

variable "allocated_storage" {
  description = "Initial allocated storage for the RDS instance, in GiB"
  type        = number
  default     = 20

  validation {
    condition     = var.allocated_storage >= 20
    error_message = "allocated_storage must be at least 20 GiB."
  }
}

variable "max_allocated_storage" {
  description = "Upper limit for RDS storage autoscaling, in GiB"
  type        = number
  default     = 100
}

variable "storage_type" {
  description = "Storage type for the RDS instance"
  type        = string
  default     = "gp3"
}

variable "engine" {
  description = "Database engine"
  type        = string
  default     = "postgres"
}

variable "engine_version" {
  description = "Database engine version"
  type        = string
  default     = "15.4"
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.medium"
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

variable "multi_az" {
  description = "Whether to deploy a Multi-AZ RDS instance"
  type        = bool
  default     = false
}

variable "backup_retention_period" {
  description = "Number of days to retain automated backups"
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Enable deletion protection on the RDS instance"
  type        = bool
  default     = true
}

variable "skip_final_snapshot" {
  description = "Skip final snapshot on destroy (use false in prod)"
  type        = bool
  default     = false
}

variable "kms_deletion_window_in_days" {
  description = "Waiting period before the KMS key is deleted"
  type        = number
  default     = 30
}
```

---

### `locals.tf`
```hcl
locals {
  name_prefix = "${var.project_name}-${var.environment}"

  # Basic engine -> port mapping to keep the SG rule DRY
  db_port = lookup(
    {
      postgres = 5432
      mysql    = 3306
      mariadb  = 3306
    },
    var.engine,
    5432
  )

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    ManagedBy   = "terraform"
  }
}
```

---

### `kms.tf`
```hcl
resource "aws_kms_key" "rds" {
  description             = "Customer-managed key for ${local.name_prefix} RDS encryption"
  deletion_window_in_days = var.kms_deletion_window_in_days
  enable_key_rotation     = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds-kms-key"
  })
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${local.name_prefix}-rds"
  target_key_id = aws_kms_key.rds.key_id
}
```

---

### `network.tf`
```hcl
resource "aws_db_subnet_group" "this" {
  name       = "${local.name_prefix}-db-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-db-subnet-group"
  })
}

resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds-sg"
  description = "Allow inbound DB traffic to ${local.name_prefix} RDS instance"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Database access from approved security groups"
    from_port       = local.db_port
    to_port         = local.db_port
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
```

---

### `secrets.tf`
```hcl
# Generate a strong master password rather than passing one in plaintext
resource "random_password" "master" {
  length           = 24
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "aws_secretsmanager_secret" "rds_master" {
  name       = "${local.name_prefix}-rds-master-credentials"
  kms_key_id = aws_kms_key.rds.key_id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds-master-credentials"
  })
}

resource "aws_secretsmanager_secret_version" "rds_master" {
  secret_id = aws_secretsmanager_secret.rds_master.id
  secret_string = jsonencode({
    username = var.master_username
    password = random_password.master.result
  })
}
```

---

### `rds.tf`
```hcl
resource "aws_db_instance" "this" {
  identifier = "${local.name_prefix}-rds"

  engine         = var.engine
  engine_version = var.engine_version
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = var.storage_type
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  db_name  = var.db_name
  username = var.master_username
  password = random_password.master.result

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false

  multi_az                  = var.multi_az
  backup_retention_period   = var.backup_retention_period
  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${local.name_prefix}-rds-final-snapshot"
  copy_tags_to_snapshot     = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rds"
  })

  lifecycle {
    # Password is managed via Secrets Manager after initial creation
    ignore_changes = [password]
  }
}
```

---

### `outputs.tf`
```hcl
output "rds_endpoint_address" {
  description = "Hostname of the RDS instance (no port)"
  value       = aws_db_instance.this.address
}

output "rds_endpoint" {
  description = "Full connection endpoint, host:port"
  value       = aws_db_instance.this.endpoint
}

output "rds_instance_id" {
  description = "RDS instance identifier"
  value       = aws_db_instance.this.id
}

output "rds_kms_key_arn" {
  description = "ARN of the customer-managed KMS key used for RDS encryption"
  value       = aws_kms_key.rds.arn
}

output "rds_secret_arn" {
  description = "ARN of the Secrets Manager secret holding DB credentials"
  value       = aws_secretsmanager_secret.rds_master.arn
}
```

---

### Example `terraform.tfvars`
```hcl
project_name        = "orders"
environment         = "prod"
owner               = "platform-team"
vpc_id              = "vpc-0123456789abcdef0"
private_subnet_ids  = ["subnet-0111", "subnet-0222", "subnet-0333"]
allowed_security_group_ids = ["sg-0abcdef1234567890"]
allocated_storage   = 50
instance_class      = "db.r6g.large"
```

---

## Best practices applied
- **Consistent naming**: all resources derive their name from `local.name_prefix` (`${project_name}-${environment}`).
- **Ownership tagging**: `common_tags` applied uniformly, including `Owner`, `Project`, `Environment`, `ManagedBy`.
- **Parameterised storage**: `allocated_storage` (with validation) and `max_allocated_storage` are input variables, not hardcoded.
- **Private networking**: DB subnet group built only from `private_subnet_ids`; `publicly_accessible = false`.
- **Customer-managed encryption**: dedicated `aws_kms_key` with rotation enabled, referenced by the RDS instance's `kms_key_id`.
- **Secrets hygiene**: master password generated via `random_password` and stored in Secrets Manager (encrypted with the same KMS key) instead of being hardcoded or output.
- **Safety guards**: `deletion_protection`, `skip_final_snapshot`, and `lifecycle.ignore_changes` on password prevent accidental data loss/drift.
- **Clear outputs**: `rds_endpoint_address` (and related outputs) exposed for downstream consumption without leaking secrets.