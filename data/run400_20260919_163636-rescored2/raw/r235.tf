**Terraform Configuration for RDS Instance with Customer-Managed KMS Key**
====================================================================

### Prerequisites

*   AWS account with necessary permissions
*   Terraform installed on your machine
*   AWS credentials configured

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Input variable for allocated storage
variable "allocated_storage" {
  type        = number
  description = "The allocated storage size in GB"
}

# Create a customer-managed KMS key
resource "aws_kms_key" "rds_kms_key" {
  description             = "KMS key for RDS instance encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    "Environment" = "dev"
    "Owner"      = "your-team"
  }
}

# Create a VPC
resource "aws_vpc" "rds_vpc" {
  cidr_block = "10.0.0.0/16"

  tags = {
    "Environment" = "dev"
    "Owner"      = "your-team"
  }
}

# Create a subnet group for RDS instance
resource "aws_subnet" "rds_subnet" {
  count = 2

  vpc_id            = aws_vpc.rds_vpc.id
  cidr_block        = "10.0.${count.index}.0/24"
  availability_zone = element(["us-west-2a", "us-west-2b"], count.index)

  tags = {
    "Environment" = "dev"
    "Owner"      = "your-team"
  }
}

# Create a subnet group for RDS instance
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "rds-subnet-group"
  subnet_ids = aws_subnet.rds_subnet.*.id

  tags = {
    "Environment" = "dev"
    "Owner"      = "your-team"
  }
}

# Create RDS instance
resource "aws_db_instance" "rds_instance" {
  allocated_storage    = var.allocated_storage
  engine               = "postgres"
  engine_version       = "14.5"
  instance_class       = "db.t3.micro"
  db_name              = "rds_database"
  username             = "rds_username"
  password             = "rds_password"
  port                 = 5432
  db_subnet_group_name = aws_db_subnet_group.rds_subnet_group.name
  vpc_security_group_ids = [
    aws_security_group.rds_sg.id
  ]
  kms_key_id           = aws_kms_key.rds_kms_key.arn
  storage_type         = "gp3"
  storage_throughput   = 125

  tags = {
    "Environment" = "dev"
    "Owner"      = "your-team"
  }
}

# Create security group for RDS instance
resource "aws_security_group" "rds_sg" {
  name        = "rds-sg"
  description = "Security group for RDS instance"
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
    "Environment" = "dev"
    "Owner"      = "your-team"
  }
}

# Output RDS instance endpoint
output "rds_endpoint" {
  value       = aws_db_instance.rds_instance.endpoint
  description = "RDS instance endpoint"
}
```

### Usage

1.  Initialize Terraform:

    ```bash
terraform init
```

2.  Apply the configuration:

    ```bash
terraform apply -var allocated_storage=20
```

    Replace `20` with your desired allocated storage size.

### Notes

*   Make sure to update the `region` in the provider configuration to your desired AWS region.
*   Update the `allocated_storage` variable when running `terraform apply` to set your desired storage size.
*   The `aws_kms_key` resource creates a customer-managed KMS key. You can modify its configuration as per your requirements.
*   The `aws_db_instance` resource creates an RDS instance with the specified configuration. You can modify its configuration as per your requirements.
*   The `aws_security_group` resource creates a security group for the RDS instance. You can modify its configuration as per your requirements.

### Best Practices

*   The configuration uses consistent resource naming conventions.
*   The configuration includes descriptive tags for ownership and environment.
*   The allocated storage size is parameterized as an input variable.
*   The RDS instance endpoint is exposed as an output.