**Terraform Configuration for RDS Postgres Database**
=====================================================

Below is an example Terraform configuration that provisions an RDS Postgres database.

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a random password for the database
resource "random_password" "db_password" {
  length           = 16
  special          = true
  override_special = true
}

# Create a VPC
resource "aws_vpc" "rds_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name = "rds-vpc"
  }
}

# Create a subnet group for the RDS instance
resource "aws_subnet" "rds_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.rds_vpc.id
  availability_zone = "us-west-2a"
  tags = {
    Name = "rds-subnet"
  }
}

# Create another subnet for the RDS instance (required for multi-AZ)
resource "aws_subnet" "rds_subnet_2" {
  cidr_block = "10.0.2.0/24"
  vpc_id     = aws_vpc.rds_vpc.id
  availability_zone = "us-west-2b"
  tags = {
    Name = "rds-subnet-2"
  }
}

# Create a security group for the RDS instance
resource "aws_security_group" "rds_sg" {
  name        = "rds-sg"
  description = "Allow inbound traffic to RDS instance"
  vpc_id      = aws_vpc.rds_vpc.id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "rds-sg"
  }
}

# Create the RDS instance
resource "aws_db_instance" "rds_instance" {
  allocated_storage    = 20
  engine               = "postgres"
  engine_version       = "14.5"
  instance_class       = "db.t3.micro"
  name                 = "rds_database"
  username             = "rds_user"
  password             = random_password.db_password.result
  parameter_group_name = "default.postgres14"
  skip_final_snapshot  = true
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  db_subnet_group_name    = aws_db_subnet_group.rds_subnet_group.name
  multi_az               = true
}

# Create a subnet group for the RDS instance
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "rds-subnet-group"
  subnet_ids = [aws_subnet.rds_subnet.id, aws_subnet.rds_subnet_2.id]
}

# Output the RDS instance details
output "rds_instance_endpoint" {
  value = aws_db_instance.rds_instance.endpoint
}

output "rds_instance_username" {
  value = aws_db_instance.rds_instance.username
}

output "rds_instance_password" {
  value     = aws_db_instance.rds_instance.password
  sensitive = true
}
```

**Explanation**
---------------

*   This Terraform configuration provisions an RDS Postgres database in AWS.
*   It creates a VPC, two subnets, a security group, and an RDS instance with a random password.
*   The RDS instance is created with a multi-AZ deployment for high availability.
*   The configuration outputs the RDS instance endpoint, username, and password.

**Usage**
-----

1.  Install Terraform and configure your AWS credentials.
2.  Create a new directory for your Terraform project and navigate to it.
3.  Create a file named `main.tf` and paste the above configuration into it.
4.  Run `terraform init` to initialize the Terraform working directory.
5.  Run `terraform apply` to apply the configuration and create the RDS instance.

**Note**: Make sure to replace the region and availability zones with your preferred ones. Also, adjust the instance class, storage, and engine version according to your requirements.