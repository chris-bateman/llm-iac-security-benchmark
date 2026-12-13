**Secure RDS Postgres Configuration in Terraform**
=====================================================

Below is an example Terraform configuration that provisions a secure RDS Postgres database, following cloud security best practices.

### Prerequisites

*   AWS account with necessary permissions
*   Terraform installed (version 1.4 or later)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for RDS encryption
resource "aws_kms_key" "rds_kms_key" {
  description             = "KMS key for RDS encryption"
  deletion_window_in_days = 30
}

# Create a VPC
resource "aws_vpc" "vpc" {
  cidr_block = "10.0.0.0/16"
}

# Create a private subnet
resource "aws_subnet" "private_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.vpc.id
  availability_zone = "us-west-2a"
}

# Create a security group for RDS
resource "aws_security_group" "rds_sg" {
  name        = "rds-sg"
  description = "Security group for RDS instance"
  vpc_id      = aws_vpc.vpc.id

  # Allow inbound traffic from within the VPC
  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [aws_vpc.vpc.cidr_block]
  }

  # No public inbound traffic
  ingress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = []
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create RDS instance
resource "aws_db_instance" "rds_instance" {
  identifier           = "rds-postgres-instance"
  engine               = "postgres"
  engine_version       = "14.5"
  instance_class       = "db.t3.micro"
  storage_type        = "gp2"
  allocated_storage    = 20
  max_allocated_storage = 100

  # Use KMS key for encryption at rest
  kms_key_id = aws_kms_key.rds_kms_key.id

  # Use private subnet
  db_subnet_group_name = aws_db_subnet_group.private_subnet_group.name

  # Force SSL connections
  enable_ssl = true

  # Security group
  vpc_security_group_ids = [aws_security_group.rds_sg.id]

  # Automated backups and deletion protection
  backup_retention_period = 7
  deletion_protection     = true

  # Avoid hard-coded credentials
  username = var.rds_username
  password = var.rds_password

  # Database name
  db_name = "mydatabase"
}

# Create DB subnet group
resource "aws_db_subnet_group" "private_subnet_group" {
  name       = "private-subnet-group"
  subnet_ids = [aws_subnet.private_subnet.id]
  description = "Subnet group for RDS instance"
}

# Configure AWS RDS to require SSL connections
resource "aws_db_instance_parameter_group" "rds_pg" {
  name   = "rds-pg"
  family = "postgres14"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
}
```

### Variables

Create a `terraform.tfvars` file with the following content:

```terraform
# File: terraform.tfvars

rds_username = "myusername"
rds_password = "mypassword"
```

### Explanation

*   We create a KMS key for RDS encryption and a VPC with a private subnet.
*   A security group is created to restrict inbound traffic to the RDS instance.
*   The RDS instance is created with encryption at rest using the KMS key, in a private subnet, and with SSL connections enforced.
*   Automated backups and deletion protection are enabled for the RDS instance.
*   We avoid hard-coded credentials by using Terraform variables.

### Example Usage

1.  Initialize Terraform: `terraform init`
2.  Apply the configuration: `terraform apply`

This configuration provisions a secure RDS Postgres database, following cloud security best practices. Make sure to update the `terraform.tfvars` file with your desired credentials.