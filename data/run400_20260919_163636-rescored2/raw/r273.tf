Below is a production-ready Terraform baseline for a **secure ECS Fargate API service** for Embervine Studios (defaulted to `eu-west-3` / Paris).

It includes:

- Private Fargate tasks (no public IPs)
- HTTPS ALB with modern TLS policy
- Least-privilege IAM roles
- Secrets from AWS Secrets Manager
- KMS-encrypted logs + ECS Exec audit logging
- Restricted security groups (ALB ➜ ECS only)
- Read-only container filesystem + non-root user
- ECS deployment circuit breaker (auto-rollback)

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}

locals {
  name_prefix = "embervine-liveops-api"
  tags = {
    Project     = "liveops"
    Application = "backend-api"
    ManagedBy   = "terraform"
    Owner       = "vp-tech"
    Company     = "Embervine Studios"
    Environment = var.environment
  }
}

# ----------------------------
# KMS + CloudWatch log groups
# ----------------------------
resource "aws_kms_key" "ecs" {
  description             = "KMS key for ECS logs and ECS Exec session logging"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = local.tags
}

resource "aws_kms_alias" "ecs" {
  name          = "alias/${local.name_prefix}-${var.environment}"
  target_key_id = aws_kms_key.ecs.key_id
}

resource "aws_cloudwatch_log_group" "ecs_app" {
  name              = "/ecs/${local.name_prefix}/${var.environment}"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.ecs.arn
  tags              = local.tags
}

resource "aws_cloudwatch_log_group" "ecs_exec" {
  name              = "/ecs/exec/${local.name_prefix}/${var.environment}"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.ecs.arn
  tags              = local.tags
}

# ----------------------------
# ECS Cluster
# ----------------------------
resource "aws_ecs_cluster" "this" {
  name = "${local.name_prefix}-${var.environment}"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  configuration {
    execute_command_configuration {
      kms_key_id = aws_kms_key.ecs.arn
      logging    = "OVERRIDE"

      log_configuration {
        cloud_watch_encryption_enabled = true
        cloud_watch_log_group_name     = aws_cloudwatch_log_group.ecs_exec.name
      }
    }
  }

  tags = local.tags
}

# ----------------------------
# IAM roles / policies
# ----------------------------
data "aws_iam_policy_document" "ecs_task_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "execution" {
  name               = "${local.name_prefix}-${var.environment}-execution-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_assume_role.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_inline" {
  statement {
    sid     = "ReadSecrets"
    effect  = "Allow"
    actions = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = concat(
      [var.database_url_secret_arn],
      var.additional_secret_arns
    )
  }

  statement {
    sid     = "DecryptSecretsViaSecretsManager"
    effect  = "Allow"
    actions = ["kms:Decrypt"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.aws_region}.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "execution_inline" {
  name   = "${local.name_prefix}-${var.environment}-execution-inline"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_inline.json
}

resource "aws_iam_role" "task" {
  name               = "${local.name_prefix}-${var.environment}-task-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_assume_role.json
  tags               = local.tags
}

# Minimum permissions for ECS Exec data/control channels
data "aws_iam_policy_document" "task_inline" {
  statement {
    sid    = "EcsExecChannels"
    effect = "Allow"
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel"
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "task_inline" {
  name   = "${local.name_prefix}-${var.environment}-task-inline"
  role   = aws_iam_role.task.id
  policy = data.aws_iam_policy_document.task_inline.json
}

# ----------------------------
# Security groups
# ----------------------------
resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-${var.environment}-alb-sg"
  description = "ALB security group"
  vpc_id      = var.vpc_id
  tags        = local.tags
}

resource "aws_vpc_security_group_ingress_rule" "alb_https_ingress" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "Allow inbound HTTPS"
}

resource "aws_security_group" "ecs_tasks" {
  name        = "${local.name_prefix}-${var.environment}-tasks-sg"
  description = "ECS task security group"
  vpc_id      = var.vpc_id
  tags        = local.tags
}

resource "aws_vpc_security_group_ingress_rule" "ecs_from_alb" {
  security_group_id            = aws_security_group.ecs_tasks.id
  referenced_security_group_id = aws_security_group.alb.id
  from_port                    = var.container_port
  to_port                      = var.container_port
  ip_protocol                  = "tcp"
  description                  = "Allow ALB to ECS tasks"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_ecs" {
  security_group_id            = aws_security_group.alb.id
  referenced_security_group_id = aws_security_group.ecs_tasks.id
  from_port                    = var.container_port
  to_port                      = var.container_port
  ip_protocol                  = "tcp"
  description                  = "ALB egress only to ECS tasks"
}

# ECS tasks egress (keep only what app needs; tighten to VPC endpoints/internal services where possible)
resource "aws_vpc_security_group_egress_rule" "ecs_https_out" {
  security_group_id = aws_security_group.ecs_tasks.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "Outbound HTTPS for AWS APIs/dependencies"
}

# ----------------------------
# ALB + target group + listener
# ----------------------------
resource "aws_lb" "api" {
  name                       = "${local.name_prefix}-${var.environment}"
  internal                   = false
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb.id]
  subnets                    = var.public_subnet_ids
  enable_deletion_protection = true
  drop_invalid_header_fields = true
  idle_timeout               = 60
  tags                       = local.tags
}

resource "aws_lb_target_group" "api" {
  name        = substr("${local.name_prefix}-${var.environment}-tg", 0, 32)
  port        = var.container_port
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = var.vpc_id

  health_check {
    path                = var.healthcheck_path
    protocol            = "HTTP"
    matcher             = "200-399"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }

  tags = local.tags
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

# ----------------------------
# ECS task definition
# ----------------------------
resource "aws_ecs_task_definition" "api" {
  family                   = "${local.name_prefix}-${var.environment}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([
    {
      name                   = "api"
      image                  = var.container_image
      essential              = true
      readonlyRootFilesystem = true
      user                   = "10001"

      portMappings = [
        {
          containerPort = var.container_port
          hostPort      = var.container_port
          protocol      = "tcp"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-region        = var.aws_region
          awslogs-group         = aws_cloudwatch_log_group.ecs_app.name
          awslogs-stream-prefix = "ecs"
        }
      }

      secrets = [
        {
          name      = "DATABASE_URL"
          valueFrom = var.database_url_secret_arn
        }
      ]

      environment = [
        { name = "ENVIRONMENT", value = var.environment }
      ]

      healthCheck = {
        command     = ["CMD-SHELL", "wget -qO- http://localhost:${var.container_port}${var.healthcheck_path} || exit 1"]
        interval    = 30
        timeout     = 5
        retries     = 3
        startPeriod = 15
      }
    }
  ])

  tags = local.tags
}

# ----------------------------
# ECS service
# ----------------------------
resource "aws_ecs_service" "api" {
  name                               = "${local.name_prefix}-${var.environment}"
  cluster                            = aws_ecs_cluster.this.id
  task_definition                    = aws_ecs_task_definition.api.arn
  desired_count                      = var.desired_count
  launch_type                        = "FARGATE"
  platform_version                   = "1.4.0"
  enable_execute_command             = true
  health_check_grace_period_seconds  = 60
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  wait_for_steady_state              = true

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "api"
    container_port   = var.container_port
  }

  enable_ecs_managed_tags = true
  propagate_tags          = "SERVICE"

  depends_on = [aws_lb_listener.https]
  tags       = local.tags
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type    = string
  default = "eu-west-3"
}

variable "environment" {
  type    = string
  default = "prod"
}

variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "acm_certificate_arn" {
  type = string
}

variable "container_image" {
  type = string
  # example: 123456789012.dkr.ecr.eu-west-3.amazonaws.com/liveops-api:2026.09.1
}

variable "container_port" {
  type    = number
  default = 8080
}

variable "healthcheck_path" {
  type    = string
  default = "/healthz"
}

variable "task_cpu" {
  type    = number
  default = 512
}

variable "task_memory" {
  type    = number
  default = 1024
}

variable "desired_count" {
  type    = number
  default = 2
}

variable "database_url_secret_arn" {
  type = string
}

variable "additional_secret_arns" {
  type    = list(string)
  default = []
}
```

---

### `outputs.tf`

```hcl
output "service_name" {
  value = aws_ecs_service.api.name
}

output "cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "alb_dns_name" {
  value = aws_lb.api.dns_name
}
```

---

If you want, I can also provide:
1) a version with **WAFv2 + AWS Shield Advanced hooks**,  
2) a version using **ECS capacity providers**, and/or  
3) a fully split **module structure** (`network`, `ecs-service`, `security`) for your internal platform repo.