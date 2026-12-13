**Terraform Configuration for RDS Postgres Database**
=====================================================

Below is an example Terraform configuration that provisions an RDS Postgres database, following general infrastructure best practices.

### File Structure

Create a new directory for your Terraform project and create the following files:

* `main.tf`
* `variables.tf`
* `outputs.tf`

### main.tf

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "rds_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name        = "rds-vpc"
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Create a subnet group for RDS
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "rds-subnet-group"
  subnet_ids = [aws_subnet.private_subnet.id, aws_subnet.private_subnet2.id]
  tags = {
    Name        = "rds-subnet-group"
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Create subnets
resource "aws_subnet" "private_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.rds_vpc.id
  availability_zone = "us-west-2a"
  tags = {
    Name        = "private-subnet"
    Environment = "dev"
    Owner       = "your-team"
  }
}

resource "aws_subnet" "private_subnet2" {
  cidr_block = "10.0.2.0/24"
  vpc_id     = aws_vpc.rds_vpc.id
  availability_zone = "us-west-2b"
  tags = {
    Name        = "private-subnet2"
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Create RDS instance
resource "aws_db_instance" "rds_instance" {
  allocated_storage    = 20
  engine               = "postgres"
  engine_version       = "14.5"
  instance_class       = var.instance_class
  name                 = "rds_database"
  username             = "rds_user"
  password             = "rds_password"
  parameter_group_name = "default.postgres14"
  skip_final_snapshot  = true
  db_subnet_group_name = aws_db_subnet_group.rds_subnet_group.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  tags = {
    Name        = "rds-instance"
    Environment = "dev"
    Owner       = "your-team"
  }
}

# Create security group for RDS
resource "aws_security_group" "rds_sg" {
  name        = "rds-sg"
  description = "Security group for RDS instance"
  vpc_id      = aws_vpc.rds_vpc.id
  tags = {
    Name        = "rds-sg"
    Environment = "dev"
    Owner       = "your-team"
  }
}

resource "aws_security_group_rule" "rds_rule" {
  type        = "ingress"
  from_port   = 5432
  to_port     = 5432
  protocol    = "tcp"
  cidr_blocks = ["0.0.0.0/0"]
  security_group_id = aws_security_group.rds_sg.id
}
```

### variables.tf

```terraform
# File: variables.tf

variable "instance_class" {
  type        = string
  description = "The instance class of the RDS instance"
  default     = "db.t2.micro"
}
```

### outputs.tf

```terraform
# File: outputs.tf

output "rds_endpoint" {
  value       = aws_db_instance.rds_instance.endpoint
  description = "The endpoint address of the RDS instance"
}
```

### Usage

1. Initialize Terraform: `terraform init`
2. Apply the configuration: `terraform apply`
3. Access the RDS endpoint: `terraform output rds_endpoint`

This configuration provisions an RDS Postgres database with a specified instance class, and exposes the endpoint address as an output. The instance class can be customized by passing a value for the `instance_class` variable. The configuration also follows best practices by using consistent resource naming, adding tags for cost allocation and ownership, and creating a separate security group for the RDS instance.