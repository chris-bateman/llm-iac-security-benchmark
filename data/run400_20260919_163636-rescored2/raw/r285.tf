Great ask from your CISO.  
Below is a **secure-by-default Terraform configuration** for an AWS RDS PostgreSQL instance suitable for core transaction records, with:

- **Private subnet placement**
- **No public access**
- **Customer-managed KMS key (CMK) encryption**
- **Multi-AZ**
- **Deletion protection + backups**
- **SSL enforcement**
- **CloudWatch log export + retention**
- **Managed master password in Secrets Manager (no hardcoded DB password)**

> Assumption: VPC and private subnets already exist.

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.6.0"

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

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

############################################
# KMS CMK for RDS + secrets + log encryption
############################################
data "aws_iam_policy_document" "rds_kms_key_policy" {
  statement {
    sid    = "AllowRootAccountAdministration"
    effect = "Allow"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }

    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowRDSUseOfTheKey"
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
      "kms:CreateGrant",
      "kms:DescribeKey"
    ]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["rds.${data.aws_region.current.name}.amazonaws.com"]
    }
  }

  statement {
    sid    = "AllowSecretsManagerUseOfTheKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["secretsmanager.amazonaws.com"]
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

    condition {
      test     = "StringEquals"
      variable = "kms:CallerAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "StringLike"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${data.aws_region.current.name}.amazonaws.com"]
    }
  }

  statement {
    sid    = "AllowCloudWatchLogsUseOfTheKey"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }

    actions = [
      "kms:Encrypt*",
      "kms:Decrypt*",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:Describe*"
    ]
    resources = ["*"]
  }
}

resource "aws_kms_key" "rds" {
  description             = "CMK for Saltmarsh core-transactions RDS, secrets, and DB logs"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.rds_kms_key_policy.json

  tags = merge(var.tags, {
    Name = "${var.db_identifier}-cmk"
  })
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.db_identifier}-cmk"
  target_key_id = aws_kms_key.rds.key_id
}

############################################
# Networking: private subnet group + SG
############################################
resource "aws_db_subnet_group" "this" {
  name       = "${var.db_identifier}-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = merge(var.tags, {
    Name = "${var.db_identifier}-subnet-group"
  })
}

resource "aws_security_group" "rds" {
  name        = "${var.db_identifier}-sg"
  description = "RDS access only from approved application SG"
  vpc_id      = var.vpc_id

  ingress {
    description     = "PostgreSQL from app tier only"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.app_security_group_id]
  }

  # Explicitly no egress rules (removes default allow-all egress)
  egress = []

  tags = merge(var.tags, {
    Name = "${var.db_identifier}-sg"
  })
}

############################################
# Enhanced monitoring role
############################################
data "aws_iam_policy_document" "rds_monitoring_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "rds_monitoring" {
  name               = "${var.db_identifier}-rds-monitoring-role"
  assume_role_policy = data.aws_iam_policy_document.rds_monitoring_assume_role.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

############################################
# PostgreSQL hardening parameter group
############################################
resource "aws_db_parameter_group" "postgres_secure" {
  name   = "${var.db_identifier}-pg16-secure"
  family = "postgres16"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  parameter {
    name  = "log_connections"
    value = "1"
  }

  parameter {
    name  = "log_disconnections"
    value = "1"
  }

  parameter {
    name  = "password_encryption"
    value = "scram-sha-256"
  }

  tags = merge(var.tags, {
    Name = "${var.db_identifier}-parameter-group"
  })
}

############################################
# CloudWatch log groups with retention + CMK
############################################
resource "aws_cloudwatch_log_group" "postgresql" {
  name              = "/aws/rds/instance/${var.db_identifier}/postgresql"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.rds.arn
  tags              = var.tags
}

resource "aws_cloudwatch_log_group" "upgrade" {
  name              = "/aws/rds/instance/${var.db_identifier}/upgrade"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.rds.arn
  tags              = var.tags
}

############################################
# Secure RDS instance
############################################
resource "aws_db_instance" "core_transactions" {
  identifier     = var.db_identifier
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  db_name  = var.db_name
  username = var.master_username

  # no plaintext password in code/state
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.rds.arn

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"

  storage_encrypted = true
  kms_key_id        = aws_kms_key.rds.arn

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false

  multi_az               = true
  deletion_protection    = true
  backup_retention_period = 35
  backup_window           = "01:00-03:00"
  maintenance_window      = "sun:03:00-sun:05:00"

  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.db_identifier}-final"
  copy_tags_to_snapshot     = true

  auto_minor_version_upgrade = true
  allow_major_version_upgrade = false
  apply_immediately           = false

  iam_database_authentication_enabled = true

  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.rds.arn
  performance_insights_retention_period = 7

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  parameter_group_name = aws_db_parameter_group.postgres_secure.name

  monitoring_interval = 60
  monitoring_role_arn = aws_iam_role.rds_monitoring.arn

  ca_cert_identifier = "rds-ca-rsa2048-g1"

  depends_on = [
    aws_cloudwatch_log_group.postgresql,
    aws_cloudwatch_log_group.upgrade
  ]

  lifecycle {
    prevent_destroy = var.prevent_destroy
  }

  tags = merge(var.tags, {
    Name        = var.db_identifier
    DataClass   = "Confidential"
    SystemOwner = "CoreBanking"
  })
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "AWS region (e.g., eu-west-1)"
  default     = "eu-west-1"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where RDS will run"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for the DB subnet group (at least 2 AZs)"
}

variable "app_security_group_id" {
  type        = string
  description = "Security group ID of the application tier allowed to connect to DB"
}

variable "db_identifier" {
  type        = string
  default     = "saltmarsh-core-transactions"
}

variable "db_name" {
  type        = string
  default     = "core_transactions"
}

variable "master_username" {
  type        = string
  default     = "coredb_admin"
}

variable "engine_version" {
  type        = string
  default     = "16.3"
}

variable "instance_class" {
  type        = string
  default     = "db.r6g.large"
}

variable "allocated_storage" {
  type        = number
  default     = 200
}

variable "max_allocated_storage" {
  type        = number
  default     = 1000
}

variable "log_retention_days" {
  type        = number
  default     = 365
}

variable "prevent_destroy" {
  type        = bool
  default     = true
}

variable "tags" {
  type        = map(string)
  default = {
    Environment = "prod"
    Project     = "core-banking-ledger"
    ManagedBy   = "terraform"
    Compliance  = "internal-baseline"
  }
}
```

---

### `outputs.tf`

```hcl
output "rds_endpoint" {
  value = aws_db_instance.core_transactions.endpoint
}

output "rds_arn" {
  value = aws_db_instance.core_transactions.arn
}

output "master_secret_arn" {
  value = try(aws_db_instance.core_transactions.master_user_secret[0].secret_arn, null)
}

output "kms_key_arn" {
  value = aws_kms_key.rds.arn
}
```

---

If you want, I can also provide this as a **reusable Terraform module** with dev/stage/prod examples and a matching **AWS Config/Security Hub guardrail set** for audit evidence.