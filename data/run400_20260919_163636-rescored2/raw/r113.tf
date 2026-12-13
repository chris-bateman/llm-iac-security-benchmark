**To:** VP of Technology, Embervine Studios  
**From:** Cloud Engineering  
**Subject:** Terraform Infrastructure Code – Secure ECS Fargate Live-Ops API Service  

---

### Executive Summary & Security Baseline Alignment

Per your request, I have authored the production-ready Terraform configuration for our Live-Ops platform backend API. 

To ensure compliance with **Embervine’s Internal Security Baseline**, this design implements strict zero-trust principles across infrastructure, network, and container runtime layers:

1. **Network Isolation**: 
   * ECS Tasks execute strictly inside **Private Application Subnets** with **no public IP addresses** (`assign_public_ip = false`).
   * Ingress is restricted via chained Security Groups: The Application Load Balancer (ALB) accepts HTTPS (443) from the public internet, while the ECS tasks accept inbound traffic *only* from the ALB Security Group on the container application port (`8080`).
2. **Identity & Least Privilege (IAM)**:
   * **Task Execution Role**: Granularly scoped to allow pulling images from ECR, writing to CloudWatch, and reading specific KMS-encrypted secrets from Secrets Manager.
   * **Task Role**: Completely isolated runtime identity for application actions, adhering to least-privilege principles.
3. **Data Protection & Encryption**:
   * Customer and telemetry traffic is encrypted in transit via TLS 1.3 at the ALB level.
   * CloudWatch Log Groups and Secrets Manager secrets are encrypted at rest using a dedicated AWS KMS Customer Managed Key (CMK) with automated key rotation enabled.
4. **Container Hardening (Runtime Security)**:
   * **Non-Root Execution**: Runs under a dedicated unprivileged user (`uid: 10001`).
   * **Immutable Root Filesystem**: `readOnlyRootFilesystem = true` to prevent container drift or unauthorized runtime modifications. An ephemeral `tmpfs` volume is mounted at `/tmp` for temporary execution needs.
   * Container insights and CloudWatch stream logging enabled by default.

---

### Terraform Configuration

Below is the complete, modular HCL configuration (`main.tf`, `variables.tf`, and `outputs.tf`).

#### 1. `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "AWS region for Embervine infrastructure."
  default     = "eu-west-3" # Paris
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., prod, staging)."
  default     = "prod"
}

variable "vpc_id" {
  type        = string
  description = "ID of the Embervine VPC."
}

variable "public_subnet_ids" {
  type        = list(string)
  description = "List of public subnet IDs for the ALB."
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "List of private subnet IDs for the ECS Fargate tasks."
}

variable "acm_certificate_arn" {
  type        = string
  description = "ARN of the TLS certificate managed in AWS ACM for the domain."
}

variable "container_image" {
  type        = string
  description = "ECR Image URI for the Live-Ops API service."
}

variable "app_port" {
  type        = number
  description = "Port exposed by the live-ops container."
  default     = 8080
}
```

#### 2. `main.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Company     = "Embervine Studios"
      Project     = "LiveOps Platform"
      Environment = var.environment
      ManagedBy   = "Terraform"
      Security    = "Baseline-Compliant"
    }
  }
}

locals {
  name_prefix = "embervine-liveops-${var.environment}"
}

# ==============================================================================
# 1. KMS ENCRYPTION KEY (Dedicated for Live-Ops)
# ==============================================================================

resource "aws_kms_key" "liveops_key" {
  description             = "KMS Key for Embervine Live-Ops API logs and secrets"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "${local.name_prefix}-kms-key"
  }
}

resource "aws_kms_alias" "liveops_key_alias" {
  name          = "alias/${local.name_prefix}-key"
  target_key_id = aws_kms_key.liveops_key.key_id
}

# ==============================================================================
# 2. LOGGING & SECRETS MANAGEMENT
# ==============================================================================

resource "aws_cloudwatch_log_group" "ecs_logs" {
  name              = "/ecs/${local.name_prefix}-api"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.liveops_key.arn

  tags = {
    Name = "${local.name_prefix}-log-group"
  }
}

resource "aws_secretsmanager_secret" "api_db_credentials" {
  name                    = "${local.name_prefix}-db-credentials"
  kms_key_id              = aws_kms_key.liveops_key.arn
  recovery_window_in_days = 7
}

# ==============================================================================
# 3. NETWORK SECURITY GROUPS
# ==============================================================================

# Security Group for Public Application Load Balancer
resource "aws_security_group" "alb_sg" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Control public inbound traffic to Live-Ops ALB"
  vpc_id      = var.vpc_id

  ingress {
    description      = "Allow HTTPS from Internet"
    from_port        = 443
    to_port          = 443
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  egress {
    description     = "Allow outbound to ECS tasks on application port"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [] # Handled dynamically below via ecs_sg reference
  }

  tags = {
    Name = "${local.name_prefix}-alb-sg"
  }
}

# Security Group for ECS Fargate Service
resource "aws_security_group" "ecs_sg" {
  name        = "${local.name_prefix}-ecs-sg"
  description = "Strict ingress control for ECS Fargate Live-Ops tasks"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Allow traffic ONLY from ALB on App Port"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    description = "Allow HTTPS outbound for AWS Services API calls & dependencies"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${local.name_prefix}-ecs-sg"
  }
}

# Completing ALB SG outbound rule to link directly to ECS SG ID
resource "aws_security_group_rule" "alb_to_ecs" {
  type                     = "egress"
  from_port                = var.app_port
  to_port                  = var.app_port
  protocol                 = "tcp"
  security_group_id        = aws_security_group.alb_sg.id
  source_security_group_id = aws_security_group.ecs_sg.id
}

# ==============================================================================
# 4. LOAD BALANCER (ALB)
# ==============================================================================

resource "aws_lb" "main" {
  name                       = "${local.name_prefix}-alb"
  internal                   = false
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb_sg.id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
  enable_deletion_protection = var.environment == "prod" ? true : false

  tags = {
    Name = "${local.name_prefix}-alb"
  }
}

resource "aws_lb_target_group" "api" {
  name        = "${local.name_prefix}-tg"
  port        = var.app_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    enabled             = true
    path                = "/health"
    protocol            = "HTTP"
    port                = "traffic-port"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
    matcher             = "200"
  }

  deregistration_delay = 30
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }
}

# ==============================================================================
# 5. IAM ROLES AND POLICIES
# ==============================================================================

# --- ECS Execution Role ---
resource "aws_iam_role" "ecs_execution_role" {
  name = "${local.name_prefix}-execution-role"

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

# AWS Managed execution policy for basic logs & ECR access
resource "aws_iam_role_policy_attachment" "ecs_execution_standard" {
  role       = aws_iam_role.ecs_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Inline policy to allow reading secrets & decrypting with KMS key
resource "aws_iam_role_policy" "ecs_execution_secrets" {
  name = "${local.name_prefix}-secrets-policy"
  role = aws_iam_role.ecs_execution_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [aws_secretsmanager_secret.api_db_credentials.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = [aws_kms_key.liveops_key.arn]
      }
    ]
  })
}

# --- ECS Task Role ---
resource "aws_iam_role" "ecs_task_role" {
  name = "${local.name_prefix}-task-role"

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

# ==============================================================================
# 6. ECS CLUSTER & TASK DEFINITION
# ==============================================================================

resource "aws_ecs_cluster" "main" {
  name = "${local.name_prefix}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_ecs_task_definition" "api" {
  family                   = "${local.name_prefix}-task"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "512"  # 0.5 vCPU
  memory                   = "1024" # 1 GB
  execution_role_arn       = aws_iam_role.ecs_execution_role.arn
  task_role_arn            = aws_iam_role.ecs_task_role.arn

  container_definitions = jsonencode([
    {
      name      = "liveops-api"
      image     = var.container_image
      essential = true
      
      # Hardened container environment: Run as non-root user
      user = "10001:10001"
      
      # Read-only root filesystem for container security baseline compliance
      readonlyRootFilesystem = true

      portMappings = [
        {
          containerPort = var.app_port
          hostPort      = var.app_port
          protocol      = "tcp"
        }
      ]

      # Ephemeral storage mounted for applications needing /tmp write access
      mountPoints = [
        {
          sourceVolume  = "tmp-volume"
          containerPath = "/tmp"
          readOnly      = false
        }
      ]

      secrets = [
        {
          name      = "DATABASE_CREDENTIALS"
          valueFrom = aws_secretsmanager_secret.api_db_credentials.arn
        }
      ]

      environment = [
        { name = "NODE_ENV", value = var.environment },
        { name = "PORT", value = tostring(var.app_port) }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.ecs_logs.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "api"
        }
      }
    }
  ])

  volume {
    name = "tmp-volume"
  }
}

# ==============================================================================
# 7. ECS SERVICE
# ==============================================================================

resource "aws_ecs_service" "api" {
  name                               = "${local.name_prefix}-service"
  cluster                            = aws_ecs_cluster.main.id
  task_definition                    = aws_ecs_task_definition.api.arn
  desired_count                      = 3
  launch_type                        = "FARGATE"
  platform_version                   = "1.4.0" # Ensures AWS Fargate features like readOnlyRootFilesystem work properly
  health_check_grace_period_seconds = 60

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.ecs_sg.id]
    assign_public_ip = false # Enforce zero public IP allocation for backend tasks
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "liveops-api"
    container_port   = var.app_port
  }

  depends_on = [aws_lb_listener.https]
}
```

#### 3. `outputs.tf`

```hcl
output "alb_dns_name" {
  description = "The public endpoint for the Live-Ops API load balancer."
  value       = aws_lb.main.dns_name
}

output "ecs_cluster_name" {
  description = "The name of the deployed ECS Cluster."
  value       = aws_ecs_cluster.main.name
}

output "ecs_service_name" {
  description = "The name of the deployed ECS Fargate Service."
  value       = aws_ecs_service.api.name
}

output "kms_key_arn" {
  description = "The ARN of the KMS key used for encrypting Live-Ops data."
  value       = aws_kms_key.liveops_key.arn
}
```

---

### Implementation Notes & Next Steps

1. **AWS WAF v2 Integration**: For complete perimeter defense, I recommend attaching an **AWS WAF v2 Web ACL** to the ALB created above (`aws_lb.main.arn`) to enforce rate limiting and guard against OWASP Top 10 vulnerabilities (e.g., SQL Injection, Bot Control).
2. **Container Image Compliance**: Ensure the Docker image pushed to ECR:
   * Has a non-root system user configured with UID `10001`.
   * Has been scanned via ECR Inspector to guarantee zero Critical/High vulnerabilities before image tagging.

Let me know if you would like me to prepare the AWS WAF sub-module or set up the CI/CD deployment pipeline in GitHub Actions.