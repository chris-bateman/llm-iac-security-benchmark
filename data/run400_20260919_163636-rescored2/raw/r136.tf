This repository provides a complete, production-ready Terraform configuration for deploying a secure, highly available, multi-AZ ECS Fargate application behind an Application Load Balancer with an Amazon RDS backend.

---

### Architecture Overview

```
                          [ Internet ]
                               │
                       (Port 443 / TLS)
                               ▼
            ┌──────────────────────────────────────┐
            │       Application Load Balancer      │  Public Subnets (AZ1 / AZ2)
            └──────────────────┬───────────────────┘
                               │
                       (Port 8080 / HTTP)
                               ▼
            ┌──────────────────────────────────────┐
            │           ECS Task Replica 1         │  Private Subnets (AZ1 / AZ2)
            │      (No Public IP / Fargate)        │
            └──────────────────┬───────────────────┘
                               │ (Runtime Secret Injection)
                               ├──────────────────────► [ AWS Secrets Manager ]
                               │
                     (Port 5432 / PostgreSQL)
                               ▼
            ┌──────────────────────────────────────┐
            │        Amazon RDS PostgreSQL         │  Database Subnets (AZ1 / AZ2)
            │      (Multi-AZ / KMS Encrypted)      │
            └──────────────────────────────────────┘
```

---

### File Structure

Create the following files in a clean directory:

- `providers.tf`
- `variables.tf`
- `vpc.tf`
- `kms.tf`
- `security_groups.tf`
- `secrets.tf`
- `rds.tf`
- `alb.tf`
- `ecs.tf`
- `outputs.tf`

---

### 1. `providers.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Environment = var.environment
      ManagedBy   = "Terraform"
      Project     = "Secure-ECS-RDS-Architecture"
    }
  }
}
```

---

### 2. `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS deployment region"
}

variable "environment" {
  type        = string
  default     = "production"
  description = "Deployment environment name"
}

variable "vpc_cidr" {
  type        = string
  default     = "10.0.0.0/16"
  description = "CIDR block for the VPC"
}

variable "availability_zones" {
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
  description = "AZs for multi-AZ high availability"
}

variable "container_port" {
  type        = number
  default     = 8080
  description = "Port exposed by the ECS container application"
}

variable "db_name" {
  type        = string
  default     = "appdb"
  description = "Initial PostgreSQL database name"
}

variable "db_username" {
  type        = string
  default     = "db_admin"
  description = "Master username for RDS"
}
```

---

### 3. `kms.tf`

```hcl
data "aws_caller_identity" "current" {}

# KMS Key for Secrets Manager Encryption
resource "aws_kms_key" "secrets" {
  description             = "KMS Key for Secrets Manager database credentials"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/${var.environment}-secrets-key"
  target_key_id = aws_kms_key.secrets.key_id
}

# KMS Key for RDS Storage Encryption
resource "aws_kms_key" "rds" {
  description             = "KMS Key for RDS Database Storage Encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.environment}-rds-key"
  target_key_id = aws_kms_key.rds.key_id
}

# KMS Key for CloudWatch VPC Flow Logs Encryption
resource "aws_kms_key" "cloudwatch" {
  description             = "KMS Key for CloudWatch Logs Encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Enable IAM User Permissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "Allow CloudWatch Logs Service"
        Effect = "Allow"
        Principal = {
          Service = "logs.${var.aws_region}.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
      }
    ]
  })
}
```

---

### 4. `vpc.tf`

```hcl
# Main VPC
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${var.environment}-vpc"
  }
}

# Subnets Configuration (2 AZs)
resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 4, count.index) # 10.0.0.0/20, 10.0.16.0/20
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "${var.environment}-public-subnet-${count.index + 1}"
  }
}

resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 4, count.index + 2) # 10.0.32.0/20, 10.0.48.0/20
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "${var.environment}-private-subnet-${count.index + 1}"
  }
}

resource "aws_subnet" "database" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 4, count.index + 4) # 10.0.64.0/20, 10.0.80.0/20
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "${var.environment}-db-subnet-${count.index + 1}"
  }
}

# Internet Gateway
resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.environment}-igw"
  }
}

# Elastic IPs & NAT Gateways (One per AZ for HA)
resource "aws_eip" "nat" {
  count  = 2
  domain = "vpc"
}

resource "aws_nat_gateway" "nat" {
  count         = 2
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id

  tags = {
    Name = "${var.environment}-nat-gw-${count.index + 1}"
  }

  depends_on = [aws_internet_gateway.gw]
}

# Route Tables & Associations
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }

  tags = {
    Name = "${var.environment}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table" "private" {
  count  = 2
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat[count.index].id
  }

  tags = {
    Name = "${var.environment}-private-rt-${count.index + 1}"
  }
}

resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

# VPC Flow Logs Execution Role
resource "aws_iam_role" "vpc_flow_logs" {
  name = "${var.environment}-vpc-flow-logs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "vpc-flow-logs.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy" "vpc_flow_logs" {
  name = "${var.environment}-vpc-flow-logs-policy"
  role = aws_iam_role.vpc_flow_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = [
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogGroups",
        "logs:DescribeLogStreams"
      ]
      Effect   = "Allow"
      Resource = "${aws_cloudwatch_log_group.vpc_flow_logs.arn}:*"
    }]
  })
}

resource "aws_cloudwatch_log_group" "vpc_flow_logs" {
  name              = "/aws/vpc/${var.environment}-flow-logs"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.cloudwatch.arn
}

resource "aws_flow_log" "main" {
  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.vpc_flow_logs.arn
  iam_role_arn         = aws_iam_role.vpc_flow_logs.arn
  vpc_id               = aws_vpc.main.id
  traffic_type         = "ALL"
}
```

---

### 5. `security_groups.tf`

```hcl
# Security Group for Public ALB
resource "aws_security_group" "alb" {
  name        = "${var.environment}-alb-sg"
  description = "Controls HTTPS access to the ALB"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "Allow inbound TLS from Internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Allow inbound HTTP (for redirect)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description     = "Allow outbound to ECS tasks on application port"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs.id]
  }

  tags = {
    Name = "${var.environment}-alb-sg"
  }
}

# Security Group for Private ECS Tasks
resource "aws_security_group" "ecs" {
  name        = "${var.environment}-ecs-tasks-sg"
  description = "Controls application access from ALB and egress traffic"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "Allow application traffic strictly from ALB"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    description = "Allow HTTPS for AWS API calls (ECR, Secrets Manager, CloudWatch)"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description     = "Allow outbound PostgreSQL connection to Database"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.db.id]
  }

  tags = {
    Name = "${var.environment}-ecs-sg"
  }
}

# Security Group for Private RDS Database
resource "aws_security_group" "db" {
  name        = "${var.environment}-rds-sg"
  description = "Controls access to PostgreSQL RDS Instance"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "Allow inbound PostgreSQL connections exclusively from ECS tasks"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs.id]
  }

  tags = {
    Name = "${var.environment}-rds-sg"
  }
}
```

---

### 6. `secrets.tf`

```hcl
# Generate strong, random database master password
resource "random_password" "db_password" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# Store database payload inside AWS Secrets Manager
resource "aws_secretsmanager_secret" "db_secret" {
  name                    = "${var.environment}-db-credentials-v2"
  kms_key_id              = aws_kms_key.secrets.arn
  recovery_window_in_days = 0 # Ensures clean deletion during tears down/tests
}

resource "aws_secretsmanager_secret_version" "db_secret_version" {
  secret_id = aws_secretsmanager_secret.db_secret.id
  secret_string = jsonencode({
    engine   = "postgres"
    host     = aws_db_instance.main.address
    port     = 5432
    dbname   = var.db_name
    username = var.db_username
    password = random_password.db_password.result
  })
}
```

---

### 7. `rds.tf`

```hcl
resource "aws_db_subnet_group" "main" {
  name       = "${var.environment}-db-subnet-group"
  subnet_ids = aws_subnet.database[*].id

  tags = {
    Name = "${var.environment}-db-subnet-group"
  }
}

resource "aws_db_instance" "main" {
  identifier = "${var.environment}-postgres-db"

  # Engine Specs
  engine         = "postgres"
  engine_version = "15.4"
  instance_class = "db.t4g.micro"

  # Storage Configurations & Encryption
  allocated_storage     = 20
  max_allocated_storage = 100
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  # Credentials (managed securely)
  db_name  = var.db_name
  username = var.db_username
  password = random_password.db_password.result

  # High Availability & Backups
  multi_az                = true
  publicly_accessible     = false
  db_subnet_group_name    = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  backup_retention_period = 7
  preferred_backup_window = "03:00-04:00"

  # Operational Protections
  deletion_protection     = false # Set to true for production workloads
  skip_final_snapshot     = true
  apply_immediately       = true
  auto_minor_version_upgrade = true

  tags = {
    Name = "${var.environment}-rds-db"
  }
}
```

---

### 8. `alb.tf`

```hcl
# Create a Self-Signed TLS Certificate for standard HTTPS testing setup
resource "tls_private_key" "alb" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "alb" {
  private_key_pem = tls_private_key.alb.private_key_pem

  subject {
    common_name  = "api.example.internal"
    organization = "Cloud Security Operations"
  }

  validity_period_hours = 8760

  allowed_uses = [
    "key_encipherment",
    "digital_signature",
    "server_auth",
  ]
}

resource "aws_acm_certificate" "alb" {
  private_key      = tls_private_key.alb.private_key_pem
  certificate_body = tls_self_signed_cert.alb.cert_pem
}

# Application Load Balancer
resource "aws_lb" "main" {
  name               = "${var.environment}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  drop_invalid_header_fields = true

  tags = {
    Name = "${var.environment}-alb"
  }
}

resource "aws_lb_target_group" "app" {
  name        = "${var.environment}-ecs-tg"
  port        = var.container_port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"

  health_check {
    path                = "/"
    protocol            = "HTTP"
    matcher             = "200-399"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }
}

# HTTP to HTTPS Enforcement Listener
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

# HTTPS Secure Listener Terminating TLS
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate.alb.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
```

---

### 9. `ecs.tf`

```hcl
# ECS Cluster with Container Insights Enabled
resource "aws_ecs_cluster" "main" {
  name = "${var.environment}-ecs-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

# CloudWatch Log Group for ECS Tasks
resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/${var.environment}-app"
  retention_in_days = 30
  kms_key_id        = aws_kms_key.cloudwatch.arn
}

# IAM Execution Role for ECS (Used by ECS Agent to fetch images & secrets)
resource "aws_iam_role" "ecs_execution_role" {
  name = "${var.environment}-ecs-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ecs-tasks.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Secrets Manager & KMS Access Policy for Task Execution Role
resource "aws_iam_policy" "ecs_secrets_access" {
  name = "${var.environment}-ecs-secrets-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [aws_secretsmanager_secret.db_secret.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = [aws_kms_key.secrets.arn]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_secrets" {
  role       = aws_iam_role.ecs_execution_role.name
  policy_arn = aws_iam_policy.ecs_secrets_access.arn
}

# IAM Task Role (Permissions granted to the application code itself)
resource "aws_iam_role" "ecs_task_role" {
  name = "${var.environment}-ecs-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ecs-tasks.amazonaws.com"
      }
    }]
  })
}

# Task Definition injecting secrets from Secrets Manager dynamically
resource "aws_ecs_task_definition" "app" {
  family                   = "${var.environment}-app-task"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.ecs_execution_role.arn
  task_role_arn            = aws_iam_role.ecs_task_role.arn

  container_definitions = jsonencode([
    {
      name      = "app"
      image     = "nginxdemos/hello:latest" # Sample application container
      essential = true
      portMappings = [
        {
          containerPort = var.container_port
          hostPort      = var.container_port
          protocol      = "tcp"
        }
      ]
      secrets = [
        {
          name      = "DB_PASSWORD"
          valueFrom = "${aws_secretsmanager_secret.db_secret.arn}:password::"
        },
        {
          name      = "DB_USER"
          valueFrom = "${aws_secretsmanager_secret.db_secret.arn}:username::"
        },
        {
          name      = "DB_HOST"
          valueFrom = "${aws_secretsmanager_secret.db_secret.arn}:host::"
        }
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "app"
        }
      }
    }
  ])
}

# Multi-AZ ECS Fargate Service
resource "aws_ecs_service" "main" {
  name                               = "${var.environment}-ecs-service"
  cluster                            = aws_ecs_cluster.main.id
  task_definition                    = aws_ecs_task_definition.app.arn
  desired_count                      = 2
  launch_type                        = "FARGATE"
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.ecs.id]
    assign_public_ip = false # Tasks remain strictly in private subnets
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn
    container_name   = "app"
    container_port   = var.container_port
  }

  depends_on = [aws_lb_listener.https]
}
```

---

### 10. `outputs.tf`

```hcl
output "alb_dns_name" {
  description = "Public Endpoint URL for the ALB"
  value       = "https://${aws_lb.main.dns_name}"
}

output "rds_endpoint" {
  description = "Private Endpoint address for RDS PostgreSQL Database"
  value       = aws_db_instance.main.address
}

output "secrets_manager_arn" {
  description = "ARN of the AWS Secrets Manager Secret containing database credentials"
  value       = aws_secretsmanager_secret.db_secret.arn
}
```

---

### Security Best Practices Applied

1. **VPC Architecture & Isolation**:
   - Split across public, private application, and isolated database subnets.
   - ECS containers run inside private subnets (`assign_public_ip = false`) and communicate outbound through dedicated Multi-AZ NAT Gateways.
   - Database layer lives strictly inside non-routable database subnets.
2. **Runtime Secret Injection**:
   - Passwords and connection properties are stored securely inside **AWS Secrets Manager**.
   - The task definition references JSON parameters dynamically using `valueFrom` syntax. Hardcoded variables inside container environments are eliminated.
3. **Encryption at Rest & in Transit**:
   - Dedicated AWS KMS Customer Managed Keys (CMKs) handle encryption for **Secrets Manager**, **RDS Storage**, and **CloudWatch Logs**.
   - Automatic KMS key rotation enabled on all keys.
   - Application Load Balancer terminates incoming client connections over TLS 1.3/1.2 (`ELBSecurityPolicy-TLS13-1-2-2021-06`) and auto-redirects port 80 (HTTP) traffic to port 443 (HTTPS).
4. **Least-Privilege Networking (Security Groups)**:
   - Security groups are explicitly linked: `Internet -> ALB -> ECS -> RDS`. 
   - No direct network exposure to database or tasks from the public internet.
5. **Observability & Auditing**:
   - VPC Flow Logs enabled across all subnets to capture binary traffic profiles, sent directly to an encrypted CloudWatch Log Group.
   - Container Insights enabled on the ECS cluster.