# Secure RDS PostgreSQL Terraform Configuration

Below is a production-ready Terraform configuration implementing defense-in-depth for RDS PostgreSQL: encryption at rest (KMS), enforced TLS, network isolation, least-privilege security groups, automated backups, deletion protection, and credential management via AWS Secrets Manager (no hardcoded passwords).

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
├── kms.tf
├── security_group.tf
├── secrets.tf
└── terraform.tfvars.example
```

---

## `variables.tf`

```hcl
variable "project_name" {
  description = "Project/application name used for resource naming and tagging"
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID where RDS will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group (must NOT have route to IGW)"
  type        = list(string)

  validation {
    condition     = length(var.private_subnet_ids) >= 2
    error_message = "Provide at least two private subnets across different AZs for Multi-AZ support."
  }
}

variable "allowed_app_security_group_ids" {
  description = "Security group IDs of application tiers permitted to connect to the DB (e.g., ECS/EKS/EC2 app SGs)"
  type        = list(string)
}

variable "engine_version" {
  description = "PostgreSQL engine version"
  type        = string
  default     = "16.4"
}

variable "instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.medium"
}

variable "allocated_storage" {
  description = "Initial allocated storage (GB)"
  type        = number
  default     = 50
}

variable "max_allocated_storage" {
  description = "Upper limit for storage autoscaling (GB)"
  type        = number
  default     = 200
}

variable "multi_az" {
  description = "Enable Multi-AZ deployment for HA"
  type        = bool
  default     = true
}

variable "backup_retention_period" {
  description = "Number of days to retain automated backups"
  type        = number
  default     = 14
}

variable "backup_window" {
  description = "Preferred backup window (UTC)"
  type        = string
  default     = "03:00-04:00"
}

variable "maintenance_window" {
  description = "Preferred maintenance window (UTC)"
  type        = string
  default     = "sun:04:30-sun:05:30"
}

variable "deletion_protection" {
  description = "Enable deletion protection"
  type        = bool
  default     = true
}

variable "master_username" {
  description = "Master username for the DB (not the password — password is managed by RDS/Secrets Manager)"
  type        = string
  default     = "app_admin"
}

variable "kms_deletion_window_in_days" {
  description = "Waiting period before KMS key deletion"
  type        = number
  default     = 30
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
```

---

## `kms.tf` — Dedicated CMK for RDS Encryption

```hcl
resource "aws_kms_key" "rds" {
  description             = "CMK for ${var.project_name}-${var.environment} RDS encryption at rest"
  deletion_window_in_days = var.kms_deletion_window_in_days
  enable_key_rotation     = true # Automatic annual rotation

  policy = data.aws_iam_policy_document.kms_rds_policy.json

  tags = merge(var.tags, {
    Name        = "${var.project_name}-${var.environment}-rds-kms"
    Environment = var.environment
  })
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.project_name}-${var.environment}-rds"
  target_key_id = aws_kms_key.rds.key_id
}

data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "kms_rds_policy" {
  # Root account retains full administrative control of the key
  statement {
    sid    = "EnableRootAccountAccess"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  # Allow RDS service to use the key for encrypt/decrypt operations
  statement {
    sid    = "AllowRDSServiceUse"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["rds.amazonaws.com"]
    }
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey",
      "kms:CreateGrant"
    ]
    resources = ["*"]
  }
}
```

---

## `security_group.tf` — No Public Ingress, Explicit Allow-List

```hcl
resource "aws_security_group" "rds" {
  name_prefix = "${var.project_name}-${var.environment}-rds-sg-"
  description = "Restrictive SG for RDS Postgres - no public inbound"
  vpc_id      = var.vpc_id

  # No default ingress. Explicit rules added below via aws_security_group_rule
  # to avoid inline blocks that hide drift.

  tags = merge(var.tags, {
    Name        = "${var.project_name}-${var.environment}-rds-sg"
    Environment = var.environment
  })

  lifecycle {
    create_before_destroy = true
  }
}

# Allow inbound Postgres (5432) ONLY from designated app security groups
resource "aws_security_group_rule" "ingress_from_app" {
  for_each                 = toset(var.allowed_app_security_group_ids)
  type                     = "ingress"
  from_port                = 5432
  to_port                  = 5432
  protocol                 = "tcp"
  security_group_id        = aws_security_group.rds.id
  source_security_group_id = each.value
  description               = "Postgres access from app tier SG ${each.value}"
}

# Egress restricted to VPC CIDR only (adjust if RDS needs outbound e.g. for extensions)
resource "aws_security_group_rule" "egress_vpc_only" {
  type              = "egress"
  from_port         = 0
  to_port           = 0
  protocol          = "-1"
  security_group_id = aws_security_group.rds.id
  cidr_blocks       = [data.aws_vpc.selected.cidr_block]
  description       = "Restrict egress to VPC CIDR"
}

data "aws_vpc" "selected" {
  id = var.vpc_id
}
```

---

## `secrets.tf` — Credential Management (No Hardcoding)

Using **RDS-managed master password** (native integration with Secrets Manager, automatic rotation-ready, never appears in state as plaintext, never passed via variables/CLI):

```hcl
# No password is generated or stored in Terraform state.
# RDS creates and manages the secret in AWS Secrets Manager natively
# via the `manage_master_user_password` attribute on aws_db_instance.

# Optional: dedicated CMK for the Secrets Manager secret (separate from RDS storage key)
resource "aws_kms_key" "secrets" {
  description             = "CMK for RDS master credential secret (${var.project_name}-${var.environment})"
  deletion_window_in_days = var.kms_deletion_window_in_days
  enable_key_rotation     = true

  tags = merge(var.tags, {
    Name = "${var.project_name}-${var.environment}-secrets-kms"
  })
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/${var.project_name}-${var.environment}-secrets"
  target_key_id = aws_kms_key.secrets.key_id
}
```

---

## `main.tf` — Subnet Group, Parameter Group, RDS Instance

```hcl
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
  }
}

# --- DB Subnet Group: pins RDS to private subnets only ---
resource "aws_db_subnet_group" "this" {
  name_prefix = "${var.project_name}-${var.environment}-db-subnets-"
  subnet_ids  = var.private_subnet_ids
  description = "Private subnets only - no IGW route"

  tags = merge(var.tags, {
    Name        = "${var.project_name}-${var.environment}-db-subnet-group"
    Environment = var.environment
  })
}

# --- Parameter Group: force SSL/TLS for all connections ---
resource "aws_db_parameter_group" "postgres" {
  name_prefix = "${var.project_name}-${var.environment}-pg16-"
  family      = "postgres16"
  description = "Enforces SSL and hardened settings for ${var.project_name}"

  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "immediate"
  }

  # Log connections/disconnections for auditability
  parameter {
    name  = "log_connections"
    value = "1"
  }

  parameter {
    name  = "log_disconnections"
    value = "1"
  }

  # Prevent silent failures on statement timeouts; tune per workload
  parameter {
    name  = "log_min_duration_statement"
    value = "1000" # log queries >1s
  }

  lifecycle {
    create_before_destroy = true
  }

  tags = var.tags
}

# --- Enhanced Monitoring Role ---
resource "aws_iam_role" "rds_monitoring" {
  name_prefix = "${var.project_name}-${var.environment}-rds-mon-"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "monitoring.rds.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# --- The RDS Instance ---
resource "aws_db_instance" "postgres" {
  identifier_prefix = "${var.project_name}-${var.environment}-pg-"

  # Engine
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  # Storage — encrypted with our CMK
  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  # Credentials — NO hardcoded password.
  # RDS generates, stores, and manages rotation-ready secret in Secrets Manager.
  username                   = var.master_username
  manage_master_user_password = true
  master_user_secret_kms_key_id = aws_kms_key.secrets.arn

  # Networking — private subnets, no public access
  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  multi_az               = var.multi_az

  # Enforce SSL via parameter group
  parameter_group_name = aws_db_parameter_group.postgres.name

  # Backups
  backup_retention_period   = var.backup_retention_period
  backup_window             = var.backup_window
  maintenance_window        = var.maintenance_window
  copy_tags_to_snapshot     = true
  delete_automated_backups  = false

  # Deletion protection & safe teardown
  deletion_protection      = var.deletion_protection
  skip_final_snapshot      = false
  final_snapshot_identifier = "${var.project_name}-${var.environment}-final-${formatdate("YYYYMMDDhhmmss", timestamp())}"

  # Observability
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  monitoring_interval             = 60
  monitoring_role_arn             = aws_iam_role.rds_monitoring.arn
  performance_insights_enabled    = true
  performance_insights_kms_key_id = aws_kms_key.rds.arn
  performance_insights_retention_period = 7

  # Patching hygiene
  auto_minor_version_upgrade = true
  apply_immediately          = false # avoid unplanned downtime; apply during maintenance window

  tags = merge(var.tags, {
    Name        = "${var.project_name}-${var.environment}-postgres"
    Environment = var.environment
    Compliance  = "encrypted-at-rest,ssl-enforced,private-subnet"
  })

  lifecycle {
    prevent_destroy = true # extra guard on top of deletion_protection
    ignore_changes = [
      final_snapshot_identifier, # avoid diffs from timestamp() on every plan
    ]
  }
}
```

---

## `outputs.tf`

```hcl
output "db_instance_endpoint" {
  description = "RDS connection endpoint (host:port)"
  value       = aws_db_instance.postgres.endpoint
}

output "db_instance_id" {
  value = aws_db_instance.postgres.id
}

# Secrets Manager ARN — retrieve credentials at runtime via IAM, never in TF state as plaintext
output "master_user_secret_arn" {
  description = "ARN of the Secrets Manager secret holding master credentials (managed by RDS)"
  value       = aws_db_instance.postgres.master_user_secret[0].secret_arn
}

output "kms_key_arn" {
  value = aws_kms_key.rds.arn
}

output "security_group_id" {
  value = aws_security_group.rds.id
}
```

---

## `terraform.tfvars.example`

```hcl
project_name = "myapp"
environment  = "prod"

vpc_id              = "vpc-0123456789abcdef0"
private_subnet_ids  = ["subnet-aaa111", "subnet-bbb222"]

allowed_app_security_group_ids = ["sg-0123456789abcdef0"] # e.g., ECS task SG

engine_version           = "16.4"
instance_class           = "db.r6g.large"
multi_az                 = true
backup_retention_period  = 30
deletion_protection      = true

tags = {
  Owner       = "platform-team"
  CostCenter  = "eng-1234"
  DataClass   = "confidential"
}
```

---

## How Applications Retrieve Credentials at Runtime

Since `manage_master_user_password = true`, the password is never known to Terraform or committed anywhere. Applications (e.g., in ECS/Lambda) should fetch it via IAM at runtime:

```hcl
# Example IAM policy snippet to attach to the app's execution role
data "aws_iam_policy_document" "app_secret_access" {
  statement {
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_db_instance.postgres.master_user_secret[0].secret_arn]
  }

  statement {
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.secrets.arn]
  }
}
```

Application code then calls `GetSecretValue` on that ARN using its IAM role — no static credentials in env vars, code, or CI/CD variables.

---

## Client-Side: Enforcing SSL in Connection Strings

Since `rds.force_ssl = 1` rejects any non-TLS connection, ensure client connection strings include:

```
postgresql://<user>@<endpoint>:5432/<db>?sslmode=verify-full&sslrootcert=/path/to/global-bundle.pem
```

Download the current RDS CA bundle from AWS's official [RDS CA certificates page](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.SSL.html) and mount it into your application runtime — pin the specific CA bundle version rather than fetching it dynamically at build time.

---

## Security Controls Summary

| Control | Implementation |
|---|---|
| **Encryption at rest** | Dedicated customer-managed KMS key (`storage_encrypted = true`, `kms_key_id`), rotation enabled |
| **Encryption in transit** | `rds.force_ssl = 1` parameter group setting rejects plaintext connections |
| **Network isolation** | `db_subnet_group` restricted to private subnets; `publicly_accessible = false` |
| **Least-privilege ingress** | Security group allows port 5432 only from explicitly listed app SGs — zero `0.0.0.0/0` rules |
| **Egress restriction** | SG egress limited to VPC CIDR |
| **No hardcoded credentials** | `manage_master_user_password = true` — RDS/Secrets Manager generates & stores password; app retrieves via IAM at runtime |
| **Backups** | `backup_retention_period`, defined backup window, `copy_tags_to_snapshot` |
| **Deletion protection** | `deletion_protection = true` + Terraform `prevent_destroy` lifecycle guard + mandatory final snapshot |
| **Auditability** | CloudWatch log exports (postgresql, upgrade), `log_connections`/`log_disconnections` parameters |
| **Monitoring** | Enhanced Monitoring (60s interval) + Performance Insights, both KMS-encrypted |
| **Patch hygiene** | `auto_minor_version_upgrade = true`, controlled maintenance window |
| **Secret encryption** | Separate CMK for the Secrets Manager secret vs. the storage encryption key (blast-radius separation) |

### Notes / Things to Adapt
- If your Terraform AWS provider version predates `manage_master_user_password` support (added in provider v5.x for this resource), fall back to `random_password` + a standalone `aws_secretsmanager_secret`/`aws_secretsmanager_secret_version`, but never reference the password directly in `aws_db_instance` outputs or logs — mark it `sensitive = true` throughout.
- Consider adding **AWS Config rules** / **Security Hub** checks (`rds-storage-encrypted`, `rds-instance-public-access-check`) as guardrails independent of Terraform.
- For stricter compliance (PCI/HIPAA), also enable **IAM database authentication** (`iam_database_authentication_enabled = true`) as an alternative/complement to password auth for specific service accounts.