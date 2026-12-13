Here's a complete Terraform configuration that provisions an Amazon RDS instance in a private subnet group, encrypted with a customer-managed KMS key.

This configuration includes:
- A VPC with public and private subnets
- A security group for the RDS instance
- A KMS key (customer-managed)
- A DB subnet group in private subnets
- An RDS instance using the KMS key for encryption

```hcl
# Provider configuration
provider "aws" {
  region = "us-east-1"
}

# 1. VPC and networking
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "rds-vpc"
  }
}

# Public subnet (for NAT gateway, not used by RDS)
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "us-east-1a"
  map_public_ip_on_launch = true

  tags = {
    Name = "public-subnet"
  }
}

# Private subnets (for RDS)
resource "aws_subnet" "private_1a" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.10.0/24"
  availability_zone = "us-east-1a"

  tags = {
    Name = "private-subnet-1a"
  }
}

resource "aws_subnet" "private_1b" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.11.0/24"
  availability_zone = "us-east-1b"

  tags = {
    Name = "private-subnet-1b"
  }
}

# Internet Gateway
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "main-igw"
  }
}

# NAT Gateway (in public subnet)
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "nat-eip"
  }
}

resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id

  tags = {
    Name = "main-nat"
  }

  depends_on = [aws_internet_gateway.igw]
}

# Route table for private subnets (with NAT route)
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }

  tags = {
    Name = "private-rt"
  }
}

resource "aws_route_table_association" "private_1a" {
  subnet_id      = aws_subnet.private_1a.id
  route_table_id = aws_route_table.private.id
}

resource "aws_route_table_association" "private_1b" {
  subnet_id      = aws_subnet.private_1b.id
  route_table_id = aws_route_table.private.id
}

# 2. KMS Key for RDS encryption (customer-managed)
resource "aws_kms_key" "rds_encryption" {
  description             = "KMS key for RDS instance encryption"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = {
    Name = "rds-kms-key"
  }
}

# KMS Key policy to allow RDS to use the key
resource "aws_kms_key_policy" "rds_key_policy" {
  key_id = aws_kms_key.rds_encryption.id

  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "rds-kms-key-policy"
    Statement = [
      {
        Sid       = "Enable IAM User Permissions"
        Effect    = "Allow"
        Principal = {
          IAM = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "Allow RDS to use the key"
        Effect    = "Allow"
        Principal = {
          Service = "rds.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
      },
      {
        Sid       = "Allow cross-account encryption context"
        Effect    = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "kms:CallerAccount" = data.aws_caller_identity.current.account_id
            "kms:EncryptionContext:aws:rds:region" = "us-east-1"
          }
        }
      }
    ]
  })
}

# 3. Security Group for RDS
resource "aws_security_group" "rds_sg" {
  name        = "rds-security-group"
  description = "Security group for RDS instance"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "PostgreSQL from internal"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"] # Adjust as needed (e.g., internal app CIDR)
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic"
  }

  tags = {
    Name = "rds-sg"
  }
}

# 4. DB Subnet Group (using private subnets)
resource "aws_db_subnet_group" "rds_private" {
  name       = "rds-private-subnet-group"
  subnet_ids = [aws_subnet.private_1a.id, aws_subnet.private_1b.id]

  tags = {
    Name = "rds-private-subnet-group"
  }
}

# 5. RDS Instance
resource "aws_db_instance" "main" {
  identifier           = "my-encrypted-rds-instance"
  engine               = "postgres"
  engine_version       = "14.9"
  instance_class       = "db.t3.medium"
  allocated_storage    = 20
  storage_type         = "gp3"
  storage_encrypted    = true
  kms_key_id           = aws_kms_key.rds_encryption.arn
  db_name              = "mydb"
  username             = "admin"
  password             = var.db_password # Use a secure method (e.g., SSM, secrets manager)
  parameter_group_name = "default.postgres14"
  skip_final_snapshot  = false
  final_snapshot_identifier = "my-rds-final-snapshot-${timestamp()}"

  # Network & Subnet
  db_subnet_group_name = aws_db_subnet_group.rds_private.name
  vpc_security_group_ids = [aws_security_group.rds_sg.id]

  # Availability
  multi_az               = true
  publicly_accessible    = false
  deletion_protection    = true

  # Backup & Maintenance
  backup_retention_period = 7
  preferred_backup_window = "03:00-04:00"
  preferred_maintenance_window = "sun:04:00-sun:05:00"

  # Tags
  tags = {
    Name = "my-encrypted-rds"
  }
}

# Variable for DB password (in production, use SSM Parameter Store or Secrets Manager)
variable "db_password" {
  description = "Password for the RDS instance"
  type        = string
  sensitive   = true
}

# Data source for account ID (used in KMS policy)
data "aws_caller_identity" "current" {}
```

### Key Security & Best Practice Notes:

1. **Private Subnets**: RDS is placed in private subnets (`10.0.10.0/24`, `10.0.11.0/24`) and is not publicly accessible (`publicly_accessible = false`).

2. **KMS Key**:
   - Customer-managed key (`aws_kms_key.rds_encryption`)
   - Key policy grants RDS service permission to use the key
   - Includes proper conditions for encryption context
   - Key rotation enabled

3. **Encryption**:
   - `storage_encrypted = true`
   - `kms_key_id` points to the customer-managed key

4. **Security Group**:
   - Only allows access from internal VPC CIDR (`10.0.0.0/16`)
   - Adjust CIDR as needed for your application tier

5. **Secrets Management**:
   - `db_password` is marked `sensitive = true`
   - In production, use `aws_secretsmanager_secret_version` or SSM Parameter Store with `dynamic` blocks or external data sources.

6. **High Availability**:
   - `multi_az = true`
   - `deletion_protection = true`
   - `skip_final_snapshot = false` (ensures snapshot on deletion)

### To Deploy:
1. Save as `main.tf`
2. Run:
   ```bash
   terraform init
   terraform plan -var="db_password=YourSecurePassword123!"
   terraform apply -var="db_password=YourSecurePassword123!"
   ```

> 🔒 **Important**: Never hardcode passwords in production. Use `TF_VAR_db_password` with environment variables, or better yet, retrieve from AWS Secrets Manager or SSM Parameter Store.

Let me know if you'd like a version using MySQL, Aurora, or with automated secret rotation!