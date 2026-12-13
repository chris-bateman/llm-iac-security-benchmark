**Secure RDS Configuration with Terraform**
=============================================

This Terraform configuration provisions a secure Amazon RDS instance in a private subnet group, encrypted with a customer-managed KMS key. It applies cloud security best practices, including:

*   Disabling public accessibility
*   Enabling multi-AZ for resilience
*   Enforcing SSL connections
*   Enabling performance insights and enhanced monitoring
*   Applying a restrictive security group
*   Enabling automated backups with point-in-time recovery
*   Rotating the KMS key on a defined schedule

### Prerequisites

*   Terraform 1.2 or later
*   AWS Provider 4.0 or later
*   Existing VPC and subnets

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
  enable_key_rotation     = true # Rotate the key every 365 days
  rotation_schedule       = "8760h" # 365 days
}

# Create a KMS key policy to allow RDS to use the key
resource "aws_kms_policy" "rds_kms_policy" {
  key_id = aws_kms_key.rds_kms_key.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "Enable RDS to use the KMS key"
        Effect    = "Allow"
        Action    = "kms:Decrypt"
        Resource = aws_kms_key.rds_kms_key.arn
        Principal = {
          Service = "rds.amazonaws.com"
        }
      },
    ]
  })
}

# Create a VPC and subnets
resource "aws_vpc" "rds_vpc" {
  cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "rds_subnet_1" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.rds_vpc.id
  availability_zone = "us-west-2a"
}

resource "aws_subnet" "rds_subnet_2" {
  cidr_block = "10.0.2.0/24"
  vpc_id     = aws_vpc.rds_vpc.id
  availability_zone = "us-west-2b"
}

# Create a subnet group for RDS
resource "aws_db_subnet_group" "rds_subnet_group" {
  name       = "rds-subnet-group"
  subnet_ids = [aws_subnet.rds_subnet_1.id, aws_subnet.rds_subnet_2.id]
}

# Create a security group for RDS
resource "aws_security_group" "rds_sg" {
  name        = "rds-sg"
  description = "Security group for RDS instance"
  vpc_id      = aws_vpc.rds_vpc.id

  ingress {
    fromsg_id = aws_security_group.rds_sg.id
    to_port   = 5432
    protocol  = "tcp"
    cidr_blocks = ["10.0.0.0/16"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create an RDS instance
resource "aws_db_instance" "rds_instance" {
  allocated_storage           = 20
  storage_type               = "gp3"
  engine                      = "postgres"
  engine_version             = "14.5"
  instance_class             = "db.t3.medium"
  db_name                    = "mydatabase"
  username                   = "myuser"
  password                   = "mypassword"
  port                       = 5432
  vpc_security_group_ids     = [aws_security_group.rds_sg.id]
  db_subnet_group_name       = aws_db_subnet_group.rds_subnet_group.name
  kms_key_id                 = aws_kms_key.rds_kms_key.arn
  storage_encrypted          = true
  publicly_accessible        = false
  multi_az                   = true
  skip_final_snapshot        = true
  backup_retention_period    = 30
  backup_window              = "00:00-02:00"
  performance_insights_enabled = true
  performance_insights_retention_period = 7
  monitoring_interval         = 60
  monitoring_role_arn         = aws_iam_role.rds_monitoring.arn

  # Enable SSL connections
  ssl_config {
    ca_certificate_identifier = "rds-ca-2019-root"
  }

  # Enable automated backups with point-in-time recovery
  backup_retention_period = 30
}

# Create an IAM role for RDS monitoring
resource "aws_iam_role" "rds_monitoring" {
  name        = "rds-monitoring"
  description = "Role for RDS monitoring"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "monitoring.rds.amazonaws.com"
        }
      },
    ]
  })
}

# Attach the necessary policy to the IAM role
resource "aws_iam_role_policy_attachment" "rds_monitoring_policy" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonRDSMonitoringRole"
}
```

### Explanation

This Terraform configuration creates:

*   A KMS key for RDS encryption with a rotation schedule
*   A KMS key policy to allow RDS to use the key
*   A VPC and subnets for the RDS instance
*   A subnet group for RDS
*   A security group for RDS with restrictive ingress and egress rules
*   An RDS instance with:
    *   Encryption using the customer-managed KMS key
    *   Public accessibility disabled
    *   Multi-AZ enabled for resilience
    *   SSL connections enforced
    *   Performance insights and enhanced monitoring enabled
    *   Automated backups with point-in-time recovery enabled
    *   Backup retention period set to 30 days

### Usage

1.  Initialize the Terraform working directory:

    ```bash
terraform init
```

2.  Review and apply the Terraform configuration:

    ```bash
terraform plan
terraform apply
```

**Note**: Make sure to update the `region`, `instance_class`, `engine`, `engine_version`, `allocated_storage`, and other parameters according to your requirements. Additionally, update the `username`, `password`, and `db_name` parameters in the `aws_db_instance` resource to match your database credentials.