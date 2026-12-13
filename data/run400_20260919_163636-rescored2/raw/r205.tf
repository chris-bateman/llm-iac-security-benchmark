Below is an example Terraform configuration that creates a secure RDS database instance in a private subnet, encrypted with a customer-managed key, compliant with a security baseline (assuming a baseline that includes encryption, access controls, and logging). This example assumes you're using AWS as your cloud provider, but you can adapt it for other providers as needed.

First, ensure you have the necessary provider configured:

```hcl
provider "aws" {
  region = "eu-west-1"
}
```

### Step 1: Create a Customer-Managed KMS Key

```hcl
resource "aws_kms_key" "rds_cmk" {
  description             = "KMS key for RDS encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}
```

### Step 2: Create VPC and Private Subnet

```hcl
resource "aws_vpc" "main" {
  cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "private_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.main.id
  availability_zone = "eu-west-1a"

  tags = {
    Name = "PrivateSubnet"
  }
}
```

### Step 3: Create Security Group for RDS

```hcl
resource "aws_security_group" "rds_sg" {
  name        = "rds_sg"
  description = "Security group for RDS instance"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.0.1.0/24"] # Allow from private subnet
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
```

### Step 4: Create RDS Instance

```hcl
resource "aws_db_instance" "core_transactions" {
  allocated_storage    = 20
  engine               = "postgres"
  engine_version       = "13.4"
  instance_class       = "db.t3.medium"
  name                 = "core_transactions"
  username             = "admin"
  password             = "H@Sh1CoR3!"
  port                 = 5432
  db_subnet_group_name = aws_db_subnet_group.core_transactions.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  kms_key_id           = aws_kms_key.rds_cmk.arn
  storage_encrypted   = true

  tags = {
    Name = "CoreTransactionsDB"
  }
}

resource "aws_db_subnet_group" "core_transactions" {
  name       = "core_transactions_subnet_group"
  subnet_ids = [aws_subnet.private_subnet.id]
  description = "Subnet group for core transactions database"
}
```

### Step 5: Enable Logging and Enhanced Monitoring

For compliance and monitoring, consider enabling RDS logging and enhanced monitoring. Enhanced monitoring is enabled by creating an `aws_cloudwatch_log_group` and setting `monitoring_interval` to a non-zero value.

```hcl
resource "aws_cloudwatch_log_group" "rds_log_group" {
  name = "rds-log-group"
}

resource "aws_db_instance" "core_transactions" {
  # ... other properties ...

  # Enhanced monitoring
  monitoring_interval = 60
  monitoring_role_arn = aws_iam_role.rds_monitoring.arn

  # RDS log exports
  log_retention_period = 7
  enabled_cloudwatch_logs_exports = ["postgresql"]
}

resource "aws_iam_role" "rds_monitoring" {
  name        = "rds-monitoring-role"
  description = "Role for RDS monitoring"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "monitoring.rds.amazonaws.com"
        }
        Effect = "Allow"
      }
    ]
  })
}

resource "aws_iam_role_policy" "rds_monitoring_policy" {
  name   = "rds-monitoring-policy"
  role   = aws_iam_role.rds_monitoring.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents"
        ]
        Resource = aws_cloudwatch_log_group.rds_log_group.arn
        Effect    = "Allow"
      }
    ]
  })
}
```

### Compliance with Security Baseline

- **Encryption**: Enabled through `storage_encrypted` and `kms_key_id`.
- **Access Controls**: Implemented through security groups (`aws_security_group`).
- **Logging**: Enabled through `enabled_cloudwatch_logs_exports` and `aws_cloudwatch_log_group`.

This configuration provides a secure RDS instance that meets the specified requirements. Adjustments may be necessary based on specific compliance requirements or additional security practices. Always review the latest AWS documentation and security best practices for the most current guidance.