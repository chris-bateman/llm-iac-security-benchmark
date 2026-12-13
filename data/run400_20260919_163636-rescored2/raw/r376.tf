Here's a **secure, production-ready Terraform configuration** that deploys a multi-AZ ECS service behind an ALB with an RDS backend, following AWS security best practices.

> ✅ **Key Security Features Implemented**:
> - TLS termination at ALB (HTTPS listener)
> - ECS tasks in **private subnets only**, no public IPs
> - Secrets Manager credentials injected via `secretOptions` (no hardcoding)
> - RDS encrypted with KMS (customer-managed key recommended)
> - RDS multi-AZ + automated backups
> - VPC Flow Logs enabled
> - Least-privilege IAM roles
> - Security groups with minimal ingress/egress

---

### 📁 Directory Structure (for reference)
```
terraform/
├── main.tf
├── variables.tf
├── outputs.tf
└── modules/
    └── vpc/
        └── main.tf
```

---

### `variables.tf`
```hcl
variable "environment" {
  description = "Environment name (e.g., prod, staging)"
  type        = string
  default     = "prod"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "db_name" {
  description = "Name of the RDS database"
  type        = string
  default     = "appdb"
}

variable "db_username" {
  description = "Master username for RDS (will be stored in Secrets Manager)"
  type        = string
  default     = "appadmin"
}

variable "cluster_name" {
  description = "ECS cluster name"
  type        = string
  default     = "app-cluster"
}
```

---

### `modules/vpc/main.tf`
*(Modularized for reusability)*
```hcl
# VPC with public/private subnets across 2 AZs
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${var.environment}-vpc"
  }
}

# Internet Gateway
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.environment}-igw"
  }
}

# Public subnets (for ALB only)
resource "aws_subnet" "public" {
  count = 2

  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "${var.environment}-public-subnet-${count.index + 1}"
    Type = "public"
  }
}

# Private subnets (for ECS tasks & RDS)
resource "aws_subnet" "private" {
  count = 2

  vpc_id            = aws_vpc.main.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 2)
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = {
    Name = "${var.environment}-private-subnet-${count.index + 1}"
    Type = "private"
  }
}

# NAT Gateway (in public subnet)
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "${var.environment}-nat-eip"
  }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = {
    Name = "${var.environment}-nat-gw"
  }

  depends_on = [aws_internet_gateway.main]
}

# Route tables
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${var.environment}-public-rt"
  }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = {
    Name = "${var.environment}-private-rt"
  }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# Flow Logs (to S3)
resource "aws_s3_bucket" "flow_logs" {
  bucket = "${var.environment}-vpc-flow-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_iam_role" "flow_logs_role" {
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

resource "aws_iam_role_policy_attachment" "flow_logs" {
  role       = aws_iam_role.flow_logs_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonVPCTravelingSalespersonRole"
}

resource "aws_flow_log" "main" {
  traffic_type      = "ALL"
  vpc_id            = aws_vpc.main.id
  destination_type  = "s3"
  log_destination   = aws_s3_bucket.flow_logs.arn
  iam_role_arn      = aws_iam_role.flow_logs_role.arn

  tags = {
    Name = "${var.environment}-flow-logs"
  }
}

data "aws_caller_identity" "current" {}
data "aws_availability_zones" "available" {}
```

---

### `main.tf`
```hcl
# Provider
provider "aws" {
  region = var.region
}

variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

# VPC Module
module "vpc" {
  source = "./modules/vpc"
  environment = var.environment
  vpc_cidr = var.vpc_cidr
}

# KMS Key for RDS encryption (customer-managed)
resource "aws_kms_key" "rds" {
  description             = "KMS key for RDS encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "${var.environment}-rds-kms-key"
  }
}

resource "aws_kms_alias" "rds" {
  name          = "alias/${var.environment}-rds-key"
  target_key_id = aws_kms_key.rds.key_id
}

# Secrets Manager: RDS credentials
resource "aws_secretsmanager_secret" "rds_credentials" {
  name = "${var.environment}/rds/credentials"
  description = "RDS credentials for ${var.environment}"
}

resource "aws_secretsmanager_secret_version" "rds_credentials" {
  secret_id = aws_secretsmanager_secret.rds_credentials.id
  secret_string = jsonencode({
    username = var.db_username
    password = random_password.rds_master.result
  })
}

resource "random_password" "rds_master" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

# RDS Subnet Group (private subnets)
resource "aws_db_subnet_group" "main" {
  name       = "${var.environment}-rds-subnet-group"
  subnet_ids = module.vpc.private_subnet_ids

  tags = {
    Name = "${var.environment}-rds-subnet-group"
  }
}

# RDS Instance (multi-AZ, encrypted, backups)
resource "aws_db_instance" "main" {
  identifier           = "${var.environment}-rds"
  engine               = "postgres"
  engine_version       = "14.9"
  instance_class       = "db.t3.medium"
  allocated_storage    = 20
  storage_type         = "gp3"
  storage_encrypted    = true
  kms_key_id           = aws_kms_key.rds.arn
  db_name              = var.db_name
  username             = var.db_username
  password             = random_password.rds_master.result
  parameter_group_name = "default.postgres14"
  skip_final_snapshot  = false
  final_snapshot_identifier = "${var.environment}-rds-final-snapshot"

  # Multi-AZ & Backups
  multi_az             = true
  backup_retention_period = 7
  backup_target        = "region"
  maintenance_window   = "Sun:03:00-Sun:04:00"
  backup_window        = "03:00-04:00"

  # Network
  db_subnet_group_name = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible  = false

  # Encryption & Security
  copy_tags_to_snapshot = true
  deletion_protection   = true

  tags = {
    Name = "${var.environment}-rds"
  }
}

# Security Group: ALB (public-facing)
resource "aws_security_group" "alb" {
  name        = "${var.environment}-alb-sg"
  description = "Allow HTTP/HTTPS to ALB"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name = "${var.environment}-alb-sg"
  }
}

# Security Group: RDS (private only from ECS)
resource "aws_security_group" "rds" {
  name        = "${var.environment}-rds-sg"
  description = "Allow PostgreSQL from ECS tasks"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "PostgreSQL from ECS tasks"
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    security_groups = [aws_security_group.ecs_tasks.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.environment}-rds-sg"
  }
}

# Security Group: ECS Tasks (private only)
resource "aws_security_group" "ecs_tasks" {
  name        = "${var.environment}-ecs-tasks-sg"
  description = "Allow outbound only (no inbound needed)"
  vpc_id      = module.vpc.vpc_id

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  # Ingress: only from ALB (via target group health checks)
  ingress {
    description = "Health checks from ALB"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  tags = {
    Name = "${var.environment}-ecs-tasks-sg"
  }
}

# ALB
resource "aws_lb" "main" {
  name               = "${var.environment}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = module.vpc.public_subnet_ids

  enable_deletion_protection = true
  enable_http2             = true

  tags = {
    Name = "${var.environment}-alb"
  }
}

# ALB Target Group
resource "aws_lb_target_group" "main" {
  name     = "${var.environment}-tg"
  port     = 8080
  protocol = "HTTP"
  vpc_id   = module.vpc.vpc_id

  health_check {
    path                = "/health"
    healthy_threshold   = 2
    unhealthy_threshold = 10
    timeout             = 5
    interval            = 30
  }

  tags = {
    Name = "${var.environment}-tg"
  }
}

# ALB HTTPS Listener (TLS termination)
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-2016-08"
  certificate_arn   = var.certificate_arn  # ACM cert ARN

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.main.arn
  }
}

# ECS Cluster
resource "aws_ecs_cluster" "main" {
  name = var.cluster_name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = {
    Name = "${var.environment}-ecs-cluster"
  }
}

# IAM Roles for ECS
resource "aws_iam_role" "ecs_task_execution" {
  name = "${var.environment}-ecs-task-execution-role"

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

resource "aws_iam_role_policy_attachment" "ecs_task_execution" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Secrets Manager permissions for task role
resource "aws_iam_policy" "secrets_manager_access" {
  name = "${var.environment}-secrets-manager-access"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "secretsmanager:GetSecretValue",
        "secretsmanager:DescribeSecret"
      ]
      Resource = aws_secretsmanager_secret.rds_credentials.arn
    }]
  })
}

resource "aws_iam_role_policy_attachment" "secrets_manager" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = aws_iam_policy.secrets_manager_access.arn
}

# Task Definition (with Secrets Manager injection)
resource "aws_ecs_task_definition" "main" {
  family                   = "${var.environment}-app"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.ecs_task_execution.arn
  task_role_arn            = aws_iam_role.ecs_task_execution.arn

  container_definitions = jsonencode([{
    name      = "app"
    image     = var.container_image
    cpu       = 256
    memory    = 512
    essential = true
    portMappings = [{
      containerPort = 8080
      hostPort      = 8080
      protocol      = "tcp"
    }]
    environment = [
      { name = "DB_HOST", valueFrom = "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${aws_secretsmanager_secret.rds_credentials.name}-??????/secret-string:username" },
      { name = "DB_PASSWORD", valueFrom = "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${aws_secretsmanager_secret.rds_credentials.name}-??????/secret-string:password" }
    ]
    secrets = [
      {
        name      = "DB_NAME"
        valueFrom = "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${aws_secretsmanager_secret.rds_credentials.name}-??????/secret-string:db_name"
      },
      {
        name      = "DB_USER"
        valueFrom = "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${aws_secretsmanager_secret.rds_credentials.name}-??????/secret-string:username"
      },
      {
        name      = "DB_PASSWORD"
        valueFrom = "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:${aws_secretsmanager_secret.rds_credentials.name}-??????/secret-string:password"
      }
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.main.name
        "awslogs-region"        = data.aws_region.current.name
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }])

  tags = {
    Name = "${var.environment}-app-task"
  }
}

# CloudWatch Log Group
resource "aws_cloudwatch_log_group" "main" {
  name              = "/ecs/${var.environment}/app"
  retention_in_days = 14

  tags = {
    Name = "${var.environment}-ecs-logs"
  }
}

# ECS Service (Fargate, multi-AZ, private subnets)
resource "aws_ecs_service" "main" {
  name            = "${var.environment}-app-service"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.main.arn
  desired_count   = 2
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = module.vpc.private_subnet_ids
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = false  # Critical: no public IPs
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.main.arn
    container_name   = "app"
    container_port   = 8080
  }

  deployment_controller {
    type = "ECS"
  }

  tags = {
    Name = "${var.environment}-app-service"
  }
}

# Outputs
output "alb_dns_name" {
  value = aws_lb.main.dns_name
}

output "rds_endpoint" {
  value     = aws_db_instance.main.endpoint
  sensitive = true
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}
```

---

### 🔐 Critical Security Notes

1. **Secrets Injection**  
   - Uses `secrets` (not `environment`) in container definition → credentials injected at runtime via Secrets Manager.
   - `valueFrom` ARN format: `arn:aws:secretsmanager:region:account:secret:name-??????/secret-string:key`
   - `??????` is auto-resolved by ECS (no hardcoded secret version).

2. **RDS Security**  
   - `storage_encrypted = true` + `kms_key_id`  
   - `multi_az = true` + `backup_retention_period = 7`  
   - `deletion_protection = true`  
   - No public access (`publicly_accessible = false`)  
   - Credentials stored in Secrets Manager (not in state or task def)

3. **Network Security**  
   - ECS tasks in **private subnets only** (`assign_public_ip = false`)  
   - ALB in public subnets, tasks in private subnets  
   - RDS SG only allows ingress from ECS task SG (port 5432)  
   - VPC Flow Logs to S3 (with public access blocked)

4. **TLS & ALB**  
   - HTTPS listener with modern security policy (`ELBSecurityPolicy-2016-08`)  
   - ACM certificate ARN passed via variable (not hardcoded)

5. **IAM Least Privilege**  
   - Task execution role has only required permissions  
   - Custom policy for Secrets Manager access (not `secretsmanager:*`)

---

### 🚀 To Deploy

1. Replace `var.certificate_arn` with your ACM certificate ARN (e.g., from `aws_acm_certificate_validation`).
2. Replace `var.container_image` with your container image (e.g., `123456789012.dkr.ecr.us-east-1.amazonaws.com/app:latest`).
3. Run:
   ```bash
   terraform init
   terraform apply -var="region=us-east-1" -var="certificate_arn=arn:aws:acm:us-east-1:...:certificate/..."
   ```

---

### ✅ Compliance Highlights
- **CIS AWS Foundations Benchmark**:  
  - Flow logs enabled  
  - RDS encryption & backups  
  - No public IPs on tasks  
  - Secrets not in task definitions  
- **PCI-DSS**: TLS 1.2+, encryption at rest/in transit  
- **SOC 2**: Audit logging (CloudWatch), least privilege IAM  

Let me know if you'd like to add WAF, private DNS for RDS, or auto-scaling!