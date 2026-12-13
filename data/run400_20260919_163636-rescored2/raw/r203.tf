**Terraform Configuration: RDS Instance with Customer-Managed KMS Key**
====================================================================

### Overview

This Terraform configuration provisions an Amazon RDS instance in a private subnet group, encrypted with a customer-managed KMS key.

### Prerequisites

*   AWS account with necessary permissions
*   Terraform installed on your machine

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a customer-managed KMS key
resource "aws_kms_key" "rds_kms_key" {
  description             = "KMS key for RDS instance encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

# Create a VPC
resource "aws_vpc" "vpc" {
  cidr_block = "10.0.0.0/16"
}

# Create a subnet group for RDS instance
resource "aws_subnet" "private_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.vpc.id
  availability_zone = "us-west-2a"
}

resource "aws_subnet" "private_subnet_2" {
  cidr_block = "10.0.2.0/24"
  vpc_id     = aws_vpc.vpc.id
  availability_zone = "us-west-2b"
}

resource "aws_db_subnet_group" "private_subnet_group" {
  name       = "private-subnet-group"
  subnet_ids = [aws_subnet.private_subnet.id, aws_subnet.private_subnet_2.id]
  description = "Subnet group for RDS instance"
}

# Create a security group for RDS instance
resource "aws_security_group" "rds_sg" {
  name        = "rds-sg"
  description = "Security group for RDS instance"
  vpc_id      = aws_vpc.vpc.id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create an RDS instance
resource "aws_db_instance" "rds_instance" {
  allocated_storage    = 20
  engine               = "postgres"
  engine_version       = "14.5"
  instance_class       = "db.t3.micro"
  db_name              = "mydatabase"
  username             = "myuser"
  password             = "mypassword"
  parameter_group_name = "default.postgres14"
  skip_final_snapshot  = true
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  db_subnet_group_name    = aws_db_subnet_group.private_subnet_group.name
  kms_key_id             = aws_kms_key.rds_kms_key.id
  storage_encrypted      = true
}
```

### Explanation

*   We create a customer-managed KMS key using the `aws_kms_key` resource.
*   We create a VPC, two private subnets, and a subnet group for the RDS instance.
*   We create a security group for the RDS instance, allowing inbound traffic on port 5432 (PostgreSQL).
*   We create an RDS instance using the `aws_db_instance` resource, specifying the customer-managed KMS key for encryption.

### Example Usage

1.  Initialize the Terraform working directory:

    ```bash
terraform init
```

2.  Apply the Terraform configuration:

    ```bash
terraform apply
```

3.  Verify that the RDS instance is created and encrypted with the customer-managed KMS key:

    ```bash
aws rds describe-db-instances --db-instance-identifier <rds_instance_id>
```

    Replace `<rds_instance_id>` with the actual ID of the RDS instance created by Terraform.

### Cleanup

To delete the resources created by Terraform, run:

```bash
terraform destroy
```