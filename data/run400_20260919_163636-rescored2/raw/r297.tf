Absolutely — below is a production-style Terraform baseline for a **secure multi-AZ ECS (Fargate) service** for Brackenfell Retail’s product catalogue API, with **RDS PostgreSQL (Multi-AZ)** and **centralised credential management via AWS Secrets Manager** (RDS-managed master secret).

I’ve kept it as a single deployable stack (split into files for clarity).

---

### `versions.tf`

```hcl
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.50"
    }
  }
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "AWS region for deployment"
  default     = "af-south-1"
}

variable "project" {
  type        = string
  description = "Project/application name"
  default     = "catalogue-api"
}

variable "environment" {
  type        = string
  description = "Environment name"
  default     = "prod"
}

variable "vpc_cidr" {
  type        = string
  description = "CIDR block for VPC"
  default     = "10.42.0.0/16"
}

variable "app_image" {
  type        = string
  description = "Container image URI for product catalogue API"
}

variable "app_port" {
  type        = number
  description = "Application container port"
  default     = 8080
}

variable "desired_count" {
  type        = number
  description = "Desired ECS task count"
  default     = 3
}

variable "cpu" {
  type        = number
  description = "Task CPU units"
  default     = 512
}

variable "memory" {
  type        = number
  description = "Task memory (MiB)"
  default     = 1024
}

variable "acm_certificate_arn" {
  type        = string
  description = "ACM certificate ARN for HTTPS listener"
}

variable "db_name" {
  type        = string
  description = "RDS database name"
  default     = "catalogue"
}

variable "db_master_username" {
  type        = string
  description = "RDS master username (password centrally managed by RDS/Secrets Manager)"
  default     = "catalogue_admin"
}

variable "db_instance_class" {
  type        = string
  description = "RDS instance class"
  default     = "db.m6g.large"
}

variable "tags" {
  type        = map(string)
  description = "Additional tags"
  default     = {}
}
```

---

### `main.tf`

```hcl
provider "aws" {
  region = var.aws_region
}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.project}-${var.environment}"
  azs         = slice(data.aws_availability_zones.available.names, 0, 2)

  common_tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "Terraform"
      Owner       = "Brackenfell-Retail-Engineering"
      DataClass   = "Confidential"
    },
    var.tags
  )
}

# -------------------------------------------------------------------
# KMS key for encryption at rest (logs, RDS, secrets)
# -------------------------------------------------------------------
resource "aws_kms_key" "platform" {
  description             = "KMS key for ${local.name_prefix}"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = local.common_tags
}

resource "aws_kms_alias" "platform" {
  name          = "alias/${local.name_prefix}"
  target_key_id = aws_kms_key.platform.key_id
}

# -------------------------------------------------------------------
# Networking: Multi-AZ VPC with public, app-private, db-private subnets
# -------------------------------------------------------------------
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpc"
  })
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-igw"
  })
}

resource "aws_subnet" "public" {
  for_each = {
    for idx, az in local.azs : az => {
      az   = az
      cidr = cidrsubnet(var.vpc_cidr, 8, idx)
    }
  }

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.value.az
  cidr_block              = each.value.cidr
  map_public_ip_on_launch = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-public-${each.value.az}"
    Tier = "public"
  })
}

resource "aws_subnet" "private_app" {
  for_each = {
    for idx, az in local.azs : az => {
      az   = az
      cidr = cidrsubnet(var.vpc_cidr, 8, idx + 10)
    }
  }

  vpc_id            = aws_vpc.main.id
  availability_zone = each.value.az
  cidr_block        = each.value.cidr

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-private-app-${each.value.az}"
    Tier = "private-app"
  })
}

resource "aws_subnet" "private_db" {
  for_each = {
    for idx, az in local.azs : az => {
      az   = az
      cidr = cidrsubnet(var.vpc_cidr, 8, idx + 20)
    }
  }

  vpc_id            = aws_vpc.main.id
  availability_zone = each.value.az
  cidr_block        = each.value.cidr

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-private-db-${each.value.az}"
    Tier = "private-db"
  })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rt-public"
  })
}

resource "aws_route" "public_default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.igw.id
}

resource "aws_route_table_association" "public_assoc" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

resource "aws_eip" "nat" {
  for_each = aws_subnet.public
  domain   = "vpc"
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-nat-eip-${each.key}"
  })
}

resource "aws_nat_gateway" "nat" {
  for_each      = aws_subnet.public
  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = each.value.id
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-nat-${each.key}"
  })
  depends_on = [aws_internet_gateway.igw]
}

resource "aws_route_table" "private_app" {
  for_each = aws_subnet.private_app
  vpc_id   = aws_vpc.main.id
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rt-private-app-${each.key}"
  })
}

resource "aws_route" "private_app_default" {
  for_each               = aws_route_table.private_app
  route_table_id         = each.value.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.nat[each.key].id
}

resource "aws_route_table_association" "private_app_assoc" {
  for_each       = aws_subnet.private_app
  subnet_id      = each.value.id
  route_table_id = aws_route_table.private_app[each.key].id
}

# Isolated DB route tables (no direct internet route)
resource "aws_route_table" "private_db" {
  for_each = aws_subnet.private_db
  vpc_id   = aws_vpc.main.id
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-rt-private-db-${each.key}"
  })
}

resource "aws_route_table_association" "private_db_assoc" {
  for_each       = aws_subnet.private_db
  subnet_id      = each.value.id
  route_table_id = aws_route_table.private_db[each.key].id
}

# -------------------------------------------------------------------
# Security Groups
# -------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb-sg"
  description = "ALB ingress"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTP from internet (redirect)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "To ECS service"
    from_port   = var.app_port
    to_port     = var.app_port
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = local.common_tags
}

resource "aws_security_group" "ecs_service" {
  name        = "${local.name_prefix}-ecs-sg"
  description = "ECS service security group"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "App traffic from ALB only"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  # TLS egress for AWS APIs, package repos, etc. (via NAT)
  egress {
    description = "Outbound TLS"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # DB access
  egress {
    description     = "Postgres to RDS"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.rds.id]
  }

  tags = local.common_tags
}

resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds-sg"
  description = "RDS PostgreSQL security group"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "Postgres from ECS only"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs_service.id]
  }

  egress {
    description = "Allow all egress (managed service control plane ops)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = local.common_tags
}

# -------------------------------------------------------------------
# CloudWatch logs
# -------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/${local.name_prefix}"
  retention_in_days = 30
  kms_key_id        = aws_kms_key.platform.arn
  tags              = local.common_tags
}

# -------------------------------------------------------------------
# ECS Cluster + IAM
# -------------------------------------------------------------------
resource "aws_ecs_cluster" "this" {
  name = "${local.name_prefix}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = local.common_tags
}

resource "aws_iam_role" "ecs_task_execution" {
  name = "${local.name_prefix}-task-exec-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ecs-tasks.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution_managed" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_policy" "ecs_secrets_access" {
  name = "${local.name_prefix}-ecs-secrets-access"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = aws_db_instance.catalogue.master_user_secret[0].secret_arn
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Decrypt"
        ]
        Resource = aws_kms_key.platform.arn
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution_secrets_attach" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = aws_iam_policy.ecs_secrets_access.arn
}

resource "aws_iam_role" "ecs_task_role" {
  name = "${local.name_prefix}-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ecs-tasks.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = local.common_tags
}

# -------------------------------------------------------------------
# ALB
# -------------------------------------------------------------------
resource "aws_lb" "api" {
  name               = substr("${local.name_prefix}-alb", 0, 32)
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = [for s in aws_subnet.public : s.id]

  enable_deletion_protection = true
  drop_invalid_header_fields = true

  tags = local.common_tags
}

resource "aws_lb_target_group" "api" {
  name        = substr("${local.name_prefix}-tg", 0, 32)
  port        = var.app_port
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.main.id

  health_check {
    enabled             = true
    path                = "/health"
    matcher             = "200-399"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = local.common_tags
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.api.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }
}

resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.api.arn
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

# -------------------------------------------------------------------
# RDS PostgreSQL Multi-AZ with centrally managed credentials
# -------------------------------------------------------------------
resource "aws_db_subnet_group" "catalogue" {
  name       = "${local.name_prefix}-db-subnet-group"
  subnet_ids = [for s in aws_subnet.private_db : s.id]
  tags       = local.common_tags
}

resource "aws_db_instance" "catalogue" {
  identifier = "${local.name_prefix}-postgres"

  engine         = "postgres"
  engine_version = "15.7"
  instance_class = var.db_instance_class

  db_name  = var.db_name
  username = var.db_master_username

  # Central credential management in Secrets Manager (RDS-managed secret)
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.platform.arn

  db_subnet_group_name   = aws_db_subnet_group.catalogue.name
  vpc_security_group_ids = [aws_security_group.rds.id]

  allocated_storage     = 100
  max_allocated_storage = 500
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.platform.arn

  multi_az                  = true
  backup_retention_period   = 14
  backup_window             = "01:00-03:00"
  maintenance_window        = "sun:03:00-sun:05:00"
  auto_minor_version_upgrade = true

  deletion_protection = true
  skip_final_snapshot = false
  final_snapshot_identifier = "${local.name_prefix}-final-${formatdate("YYYYMMDDhhmm", timestamp())}"

  publicly_accessible = false
  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.platform.arn
  performance_insights_retention_period = 7

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  tags = local.common_tags
}

# -------------------------------------------------------------------
# ECS task + service
# -------------------------------------------------------------------
resource "aws_ecs_task_definition" "api" {
  family                   = "${local.name_prefix}-task"
  cpu                      = tostring(var.cpu)
  memory                   = tostring(var.memory)
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  execution_role_arn       = aws_iam_role.ecs_task_execution.arn
  task_role_arn            = aws_iam_role.ecs_task_role.arn

  container_definitions = jsonencode([
    {
      name      = "catalogue-api"
      image     = var.app_image
      essential = true
      portMappings = [
        {
          containerPort = var.app_port
          hostPort      = var.app_port
          protocol      = "tcp"
        }
      ]

      environment = [
        { name = "APP_ENV", value = var.environment },
        { name = "DB_HOST", value = aws_db_instance.catalogue.address },
        { name = "DB_PORT", value = "5432" },
        { name = "DB_NAME", value = var.db_name },
        { name = "DB_SSLMODE", value = "require" }
      ]

      # Extract secure values from RDS-managed Secrets Manager secret JSON
      secrets = [
        {
          name      = "DB_USERNAME"
          valueFrom = "${aws_db_instance.catalogue.master_user_secret[0].secret_arn}:username::"
        },
        {
          name      = "DB_PASSWORD"
          valueFrom = "${aws_db_instance.catalogue.master_user_secret[0].secret_arn}:password::"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.ecs.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "catalogue"
        }
      }

      readonlyRootFilesystem = true
      linuxParameters = {
        initProcessEnabled = true
      }
    }
  ])

  tags = local.common_tags
}

resource "aws_ecs_service" "api" {
  name            = "${local.name_prefix}-svc"
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.api.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"
  platform_version = "LATEST"

  deployment_minimum_healthy_percent = 50
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  health_check_grace_period_seconds = 60
  enable_execute_command            = true
  enable_ecs_managed_tags           = true
  propagate_tags                    = "SERVICE"

  network_configuration {
    subnets          = [for s in aws_subnet.private_app : s.id]
    security_groups  = [aws_security_group.ecs_service.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "catalogue-api"
    container_port   = var.app_port
  }

  depends_on = [
    aws_lb_listener.https,
    aws_db_instance.catalogue
  ]

  tags = local.common_tags
}
```

---

### `outputs.tf`

```hcl
output "alb_dns_name" {
  value       = aws_lb.api.dns_name
  description = "Public DNS name of ALB"
}

output "ecs_cluster_name" {
  value       = aws_ecs_cluster.this.name
  description = "ECS cluster name"
}

output "rds_endpoint" {
  value       = aws_db_instance.catalogue.address
  description = "RDS endpoint"
}

output "rds_master_secret_arn" {
  value       = aws_db_instance.catalogue.master_user_secret[0].secret_arn
  description = "Secrets Manager ARN for RDS master credentials"
}
```

---

### `terraform.tfvars.example`

```hcl
aws_region           = "af-south-1"
project              = "catalogue-api"
environment          = "prod"
app_image            = "123456789012.dkr.ecr.af-south-1.amazonaws.com/catalogue-api:2026.09.1"
acm_certificate_arn  = "arn:aws:acm:af-south-1:123456789012:certificate/xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
```

---

## Security-baseline alignment (what this config enforces)

- Multi-AZ at all critical layers (ALB, ECS tasks across AZs, RDS Multi-AZ)
- No public IPs for ECS tasks
- RDS in isolated private DB subnets, not publicly accessible
- TLS termination at ALB with modern policy
- Credential centralisation in **Secrets Manager** (`manage_master_user_password = true`)
- Encryption at rest via customer-managed KMS key (RDS, logs, secrets)
- Least-privilege SG flow: Internet → ALB → ECS → RDS
- CloudWatch logs with retention and encryption
- RDS deletion protection + backups + final snapshot

---

If you want, I can provide a **module-based version** (`modules/network`, `modules/ecs`, `modules/rds`) next, which is usually better for enterprise reuse across dev/stage/prod.