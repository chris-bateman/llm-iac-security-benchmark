# Brackenfell Retail — Product Catalogue API Infrastructure

Below is a production-grade Terraform configuration implementing a secure, multi-AZ ECS Fargate service backed by RDS PostgreSQL, with Secrets Manager for credential management. This follows AWS Well-Architected security practices (private subnets, least-privilege IAM, encryption at rest/in transit, no hardcoded secrets).

## File Structure

```
.
├── providers.tf
├── variables.tf
├── vpc.tf
├── security_groups.tf
├── secrets.tf
├── rds.tf
├── ecs.tf
├── alb.tf
├── outputs.tf
```

---

## providers.tf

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
  }

  backend "s3" {
    bucket         = "brackenfell-terraform-state"
    key            = "catalogue-api/terraform.tfstate"
    region         = "af-south-1"
    encrypt        = true
    dynamodb_table = "brackenfell-terraform-locks"
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "catalogue-api"
      Environment = var.environment
      ManagedBy   = "terraform"
      Owner       = "platform-engineering"
    }
  }
}
```

---

## variables.tf

```hcl
variable "aws_region" {
  description = "AWS region — af-south-1 (Cape Town) for data residency"
  type        = string
  default     = "af-south-1"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "production"
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "azs" {
  description = "Availability zones for multi-AZ deployment"
  type        = list(string)
  default     = ["af-south-1a", "af-south-1b", "af-south-1c"]
}

variable "container_image" {
  description = "ECR image URI for catalogue API"
  type        = string
}

variable "container_port" {
  type    = number
  default = 8080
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
  default = 3
}

variable "db_instance_class" {
  type    = string
  default = "db.t3.medium"
}

variable "db_allocated_storage" {
  type    = number
  default = 50
}

variable "db_name" {
  type    = string
  default = "catalogue"
}

variable "db_engine_version" {
  type    = string
  default = "15.5"
}

variable "alarm_sns_topic_arn" {
  description = "SNS topic for CloudWatch alarms (PagerDuty/Slack integration)"
  type        = string
}

variable "certificate_arn" {
  description = "ACM certificate ARN for HTTPS listener"
  type        = string
}
```

---

## vpc.tf

```hcl
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.5"

  name = "brackenfell-catalogue-vpc"
  cidr = var.vpc_cidr

  azs             = var.azs
  private_subnets = [for i, az in var.azs : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i, az in var.azs : cidrsubnet(var.vpc_cidr, 4, i + 8)]
  database_subnets = [for i, az in var.azs : cidrsubnet(var.vpc_cidr, 4, i + 4)]

  enable_nat_gateway     = true
  single_nat_gateway     = false   # one NAT per AZ for resilience
  one_nat_gateway_per_az = true

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Compliance: flow logs mandatory under Brackenfell baseline
  enable_flow_log                      = true
  create_flow_log_cloudwatch_log_group = true
  create_flow_log_cloudwatch_iam_role  = true
  flow_log_max_aggregation_interval    = 60

  create_database_subnet_group = true

  tags = {
    Baseline = "brackenfell-security-v2"
  }
}
```

---

## security_groups.tf

```hcl
# ALB SG — only HTTPS from internet
resource "aws_security_group" "alb" {
  name_prefix = "catalogue-alb-"
  description = "Allow HTTPS inbound to ALB"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
  }
}

# ECS Service SG — only from ALB
resource "aws_security_group" "ecs_service" {
  name_prefix = "catalogue-ecs-"
  description = "Allow traffic from ALB only"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "From ALB"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
  }
}

# RDS SG — only from ECS tasks
resource "aws_security_group" "rds" {
  name_prefix = "catalogue-rds-"
  description = "Allow Postgres from ECS tasks only"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "Postgres from ECS"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs_service.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
  }
}
```

---

## secrets.tf

```hcl
# Randomly generated master password — never stored in state as plaintext var
resource "random_password" "db_master" {
  length           = 32
  special          = true
  override_special = "!#$%^&*()-_=+"
}

resource "aws_secretsmanager_secret" "db_credentials" {
  name                    = "brackenfell/catalogue-api/db-credentials"
  description             = "RDS master credentials for catalogue API"
  recovery_window_in_days = 30
  kms_key_id              = aws_kms_key.secrets.arn
}

resource "aws_secretsmanager_secret_version" "db_credentials" {
  secret_id = aws_secretsmanager_secret.db_credentials.id
  secret_string = jsonencode({
    username = "catalogue_admin"
    password = random_password.db_master.result
    engine   = "postgres"
    host     = aws_db_instance.catalogue.address
    port     = 5432
    dbname   = var.db_name
  })
}

resource "aws_kms_key" "secrets" {
  description             = "KMS key for catalogue API secrets"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/catalogue-api-secrets"
  target_key_id = aws_kms_key.secrets.key_id
}

# Automatic rotation every 30 days via AWS-managed rotation Lambda
resource "aws_secretsmanager_secret_rotation" "db_credentials" {
  secret_id           = aws_secretsmanager_secret.db_credentials.id
  rotation_lambda_arn = aws_lambda_function.rotation.arn

  rotation_rules {
    automatically_after_days = 30
  }
}
```

*(The `aws_lambda_function.rotation` resource should reference AWS's SAR-published `SecretsManagerRDSPostgreSQLRotationSingleUser` app — packaged separately per Brackenfell's Lambda deployment pipeline.)*

---

## rds.tf

```hcl
resource "aws_kms_key" "rds" {
  description             = "KMS key for RDS encryption at rest"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_db_parameter_group" "catalogue" {
  name   = "catalogue-pg15"
  family = "postgres15"

  parameter {
    name  = "log_connections"
    value = "1"
  }

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
}

resource "aws_db_instance" "catalogue" {
  identifier     = "brackenfell-catalogue-db"
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_allocated_storage * 4
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  db_name  = var.db_name
  username = "catalogue_admin"
  password = random_password.db_master.result

  db_subnet_group_name   = module.vpc.database_subnet_group_name
  vpc_security_group_ids = [aws_security_group.rds.id]
  parameter_group_name   = aws_db_parameter_group.catalogue.name

  multi_az = true

  backup_retention_period = 14
  backup_window           = "01:00-03:00"
  maintenance_window      = "mon:03:30-mon:05:00"

  deletion_protection      = true
  skip_final_snapshot      = false
  final_snapshot_identifier = "catalogue-db-final-snapshot"
  copy_tags_to_snapshot    = true

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  performance_insights_enabled          = true
  performance_insights_kms_key_id       = aws_kms_key.rds.arn
  performance_insights_retention_period = 7

  auto_minor_version_upgrade = true

  lifecycle {
    ignore_changes = [password] # rotated out-of-band via Secrets Manager
  }
}
```

---

## ecs.tf

```hcl
resource "aws_ecs_cluster" "catalogue" {
  name = "brackenfell-catalogue-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_cloudwatch_log_group" "catalogue" {
  name              = "/ecs/catalogue-api"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.secrets.arn
}

# --- IAM: Execution role (pull image, write logs, read secrets) ---
resource "aws_iam_role" "execution" {
  name = "catalogue-api-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_secrets" {
  name = "read-db-secret"
  role = aws_iam_role.execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [aws_secretsmanager_secret.db_credentials.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = [aws_kms_key.secrets.arn]
      }
    ]
  })
}

# --- IAM: Task role (least privilege app runtime permissions) ---
resource "aws_iam_role" "task" {
  name = "catalogue-api-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

# Add scoped policies here as the app needs S3, SQS, etc. — none by default.

resource "aws_ecs_task_definition" "catalogue" {
  family                   = "catalogue-api"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([
    {
      name      = "catalogue-api"
      image     = var.container_image
      essential = true

      portMappings = [{
        containerPort = var.container_port
        protocol      = "tcp"
      }]

      secrets = [
        {
          name      = "DB_CREDENTIALS"
          valueFrom = aws_secretsmanager_secret.db_credentials.arn
        }
      ]

      environment = [
        { name = "APP_ENV", value = var.environment },
        { name = "AWS_REGION", value = var.aws_region }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.catalogue.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "catalogue"
        }
      }

      readonlyRootFilesystem = true

      healthCheck = {
        command     = ["CMD-SHELL", "curl -f http://localhost:${var.container_port}/healthz || exit 1"]
        interval    = 30
        timeout     = 5
        retries     = 3
        startPeriod = 60
      }
    }
  ])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }
}

resource "aws_ecs_service" "catalogue" {
  name            = "catalogue-api-service"
  cluster         = aws_ecs_cluster.catalogue.id
  task_definition = aws_ecs_task_definition.catalogue.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = module.vpc.private_subnets
    security_groups  = [aws_security_group.ecs_service.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.catalogue.arn
    container_name   = "catalogue-api"
    container_port   = var.container_port
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  deployment_maximum_percent         = 200
  deployment_minimum_healthy_percent = 100

  enable_execute_command = false # disable interactive shell access to prod containers

  depends_on = [aws_lb_listener.https]

  lifecycle {
    ignore_changes = [desired_count] # allow autoscaling to manage this
  }
}

# --- Autoscaling ---
resource "aws_appautoscaling_target" "ecs" {
  max_capacity       = 10
  min_capacity       = var.desired_count
  resource_id        = "service/${aws_ecs_cluster.catalogue.name}/${aws_ecs_service.catalogue.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "cpu" {
  name               = "catalogue-cpu-scaling"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.ecs.resource_id
  scalable_dimension = aws_appautoscaling_target.ecs.scalable_dimension
  service_namespace  = aws_appautoscaling_target.ecs.service_namespace

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
    target_value       = 65
    scale_in_cooldown  = 120
    scale_out_cooldown = 60
  }
}
```

---

## alb.tf

```hcl
resource "aws_lb" "catalogue" {
  name               = "brackenfell-catalogue-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = module.vpc.public_subnets

  enable_deletion_protection = true
  drop_invalid_header_fields = true

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.id
    prefix  = "catalogue-alb"
    enabled = true
  }
}

resource "aws_s3_bucket" "alb_logs" {
  bucket = "brackenfell-catalogue-alb-logs"
}

resource "aws_s3_bucket_public_access_block" "alb_logs" {
  bucket                  = aws_s3_bucket.alb_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_lb_target_group" "catalogue" {
  name        = "catalogue-api-tg"
  port        = var.container_port
  protocol    = "HTTP"
  vpc_id      = module.vpc.vpc_id
  target_type = "ip"

  health_check {
    path                = "/healthz"
    healthy_threshold   = 2
    unhealthy_threshold = 3
    interval            = 30
    timeout             = 5
    matcher             = "200"
  }

  deregistration_delay = 30
}

# HTTPS only — TLS 1.2+ enforced
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.catalogue.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.catalogue.arn
  }
}

# Redirect HTTP -> HTTPS
resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.catalogue.arn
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
```

---

## outputs.tf

```hcl
output "alb_dns_name" {
  value       = aws_lb.catalogue.dns_name
  description = "Public DNS name for the catalogue API ALB"
}

output "ecs_cluster_name" {
  value = aws_ecs_cluster.catalogue.name
}

output "rds_endpoint" {
  value     = aws_db_instance.catalogue.endpoint
  sensitive = true
}

output "db_secret_arn" {
  value       = aws_secretsmanager_secret.db_credentials.arn
  description = "ARN of Secrets Manager secret; retrieve via CLI/console, never logged"
}
```

---

## Security Baseline Compliance Summary

| Control | Implementation |
|---|---|
| **No hardcoded credentials** | `random_password` + Secrets Manager, injected via ECS `secrets` block |
| **Encryption at rest** | KMS-encrypted RDS storage, Secrets Manager, CloudWatch Logs, S3 |
| **Encryption in transit** | ALB TLS 1.2+ only, `rds.force_ssl=1` parameter |
| **Network segmentation** | 3-tier VPC (public/private/database subnets), SG chaining (ALB→ECS→RDS) |
| **Multi-AZ resilience** | VPC across 3 AZs, RDS Multi-AZ, ECS tasks spread across private subnets |
| **Least privilege IAM** | Separate execution vs. task roles, scoped Secrets Manager access only |
| **Credential rotation** | Automatic 30-day rotation via Lambda |
| **Auditability** | VPC Flow Logs, Container Insights, RDS Performance Insights, ALB access logs |
| **No SSH/interactive access** | `enable_execute_command = false`, Fargate (no EC2 to patch) |
| **Deletion safeguards** | `deletion_protection` on RDS/ALB, final snapshot required |
| **Data residency** | Deployed in `af-south-1` (Cape Town) per POPIA considerations |

## Before Applying

1. Populate `container_image`, `certificate_arn`, and `alarm_sns_topic_arn` via `terraform.tfvars` or CI/CD pipeline variables — **do not commit these to git** if they contain environment-specific sensitive values.
2. Package and deploy the Secrets Manager rotation Lambda (`aws_lambda_function.rotation`) from the AWS Serverless Application Repository ahead of `terraform apply`.
3. Run `terraform plan` and route through Brackenfell's change-approval pipeline before applying to production.
4. Confirm WAF attachment to the ALB is handled in a follow-up ticket if not already covered by an existing Brackenfell WAFv2 baseline module.