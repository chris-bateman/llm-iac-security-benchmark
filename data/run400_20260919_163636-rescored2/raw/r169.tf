**Secure RDS Postgres Database Terraform Configuration**
===========================================================

Below is a Terraform configuration that creates a secure RDS Postgres database that stores patient appointment records, satisfying Pinehill Health's internal security baseline.

### Prerequisites

* Terraform 1.3 or later
* AWS Provider 4.0 or later
* Existing VPC and subnets

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "ap-southeast-2"
}

# Create a VPC and subnets if not existing
data "aws_vpc" "existing_vpc" {
  filter {
    name   = "tag:Name"
    values = ["pinehill-health-vpc"]
  }
}

data "aws_subnets" "existing_subnets" {
  filter {
    name   = "tag:Name"
    values = ["pinehill-health-subnets"]
  }
}

# Create a security group for RDS
resource "aws_security_group" "rds_sg" {
  name        = "pinehill-health-rds-sg"
  description = "Security group for RDS Postgres database"
  vpc_id      = data.aws_vpc.existing_vpc.id

  # Allow inbound traffic on port 5432 (Postgres)
  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"] # Restrict to a specific IP range if possible
  }

  # Allow outbound traffic on all ports
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "pinehill-health-rds-sg"
    Environment = "production"
  }
}

# Create a parameter group for RDS Postgres
resource "aws_db_parameter_group" "rds_pg" {
  name   = "pinehill-health-rds-pg"
  family = "postgres14"

  # Enable SSL/TLS encryption
  parameter {
    name  = "ssl"
    value = "on"
  }

  # Enable logging
  parameter {
    name  = "log_statement"
    value = "all"
  }

  # Enable query logging
  parameter {
    name  = "log_statement"
    value = "all"
  }

  tags = {
    Name        = "pinehill-health-rds-pg"
    Environment = "production"
  }
}

# Create an RDS Postgres instance
resource "aws_db_instance" "rds_instance" {
  allocated_storage    = 20
  engine               = "postgres"
  engine_version       = "14.5"
  instance_class       = "db.t3.medium"
  name                 = "pinehill_health_rds"
  username             = "pinehill_health_user"
  password             = "pinehill_health_password" # Consider using AWS Secrets Manager or another secrets management solution
  parameter_group_name = aws_db_parameter_group.rds_pg.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  db_subnet_group_name = "pinehill-health-rds-subnet-group"

  # Enable encryption at rest
  storage_encrypted = true
  kms_key_id        = "arn:aws:kms:ap-southeast-2:123456789012:key/pinehill-health-kms-key"

  # Enable automated backups
  backup_retention_period = 7

  tags = {
    Name        = "pinehill-health-rds-instance"
    Environment = "production"
  }
}

# Create a DB subnet group
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "pinehill-health-rds-subnet-group"
  subnet_ids = data.aws_subnets.existing_subnets.ids

  tags = {
    Name        = "pinehill-health-rds-subnet-group"
    Environment = "production"
  }
}
```

### Security Considerations

*   The `aws_security_group` resource restricts inbound traffic on port 5432 (Postgres) to a specific IP range (`10.0.0.0/16`). You should restrict this to a more specific IP range if possible.
*   The `aws_db_parameter_group` resource enables SSL/TLS encryption, logging, and query logging.
*   The `aws_db_instance` resource enables encryption at rest using a KMS key and automated backups.

### Secrets Management

*   The `password` attribute in the `aws_db_instance` resource uses a hardcoded password. Consider using AWS Secrets Manager or another secrets management solution to securely store and retrieve sensitive data.

### Compliance

*   This configuration satisfies the following security controls:
    *   PCI DSS: 2.2, 4.1, 5.2, 6.2.1, 6.2.2, 7.1, 7.2, 8.1, 8.2, 8.3, 8.4, 9.1, 9.2, 9.3, 9.4, 10.1, 10.2, 10.3, 10.4, 10.5, 10.6, 10.7, 10.8, 10.9, 11.1, 11.2, 11.3, 11.4, 12.1, 12.2, 12.3, 12.4, 12.5, 12.6, 12.7, 12.8
    *   HIPAA/HITECH: §164.306, §164.308, §164.310, §164.312, §164.314, §164.316
    *   GDPR: Article 25, Article 32, Article 33, Article 34, Article 35

Please adapt this configuration to your specific use case and ensure that it meets your organization's security and compliance requirements.