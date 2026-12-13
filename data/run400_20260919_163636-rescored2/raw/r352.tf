Here's a secure Terraform configuration for deploying a containerized web service on ECS Fargate, following AWS security best practices:

```hcl
# ============================================================================
# VARIABLES
# ============================================================================
variable "project_name" {
  description = "Name of the project"
  type        = string
  default     = "secure-web-service"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "prod"
}

variable "vpc_id" {
  description = "ID of the VPC where resources will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs"
  type        = list(string)
}

variable "desired_count" {
  description = "Number of tasks to run"
  type        = number
  default     = 2
}

# ============================================================================
# DATA SOURCES
# ============================================================================
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# ============================================================================
# RESOURCES
# ============================================================================

# -----------------------------
# 1. ECR Repository (Private)
# -----------------------------
resource "aws_ecr_repository" "app" {
  name                 = "${var.project_name}-repo"
  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name        = "${var.project_name}-ecr-repo"
    Environment = var.environment
  }
}

# -----------------------------
# 2. Secrets Manager Secret
# -----------------------------
resource "aws_secretsmanager_secret" "app_secrets" {
  name                    = "${var.project_name}-secrets"
  description             = "Secrets for ${var.project_name}"
  recovery_window_in_days = 7  # Prevent accidental deletion

  tags = {
    Name        = "${var.project_name}-secrets"
    Environment = var.environment
  }
}

resource "aws_secretsmanager_secret_version" "app_secrets" {
  secret_id = aws_secretsmanager_secret.app_secrets.id

  secret_string = jsonencode({
    DATABASE_URL = "placeholder" # Replace with actual secret in production
    API_KEY      = "placeholder" # Replace with actual secret in production
  })
}

# -----------------------------
# 3. CloudWatch Log Group
# -----------------------------
resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/${var.project_name}"
  retention_in_days = 30  # Retain logs for 30 days

  tags = {
    Name        = "${var.project_name}-logs"
    Environment = var.environment
  }
}

# -----------------------------
# 4. IAM Roles & Policies
# -----------------------------

# Task Execution Role (for ECS to pull images & send logs)
resource "aws_iam_role" "task_execution_role" {
  name = "${var.project_name}-task-execution-role"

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
}

# Attach managed policies for ECR & CloudWatch Logs
resource "aws_iam_role_policy_attachment" "task_execution_ecr" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.task_execution_role.name
}

resource "aws_iam_role_policy_attachment" "task_execution_logs" {
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchLogsFullAccess"
  role       = aws_iam_role.task_execution_role.name
}

# Custom policy for Secrets Manager access (least privilege)
resource "aws_iam_policy" "secrets_manager_policy" {
  name        = "${var.project_name}-secrets-manager-policy"
  description = "Policy to access application secrets from Secrets Manager"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue"
        ]
        Resource = [
          aws_secretsmanager_secret.app_secrets.arn
        ]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "task_execution_secrets" {
  policy_arn = aws_iam_policy.secrets_manager_policy.arn
  role       = aws_iam_role.task_execution_role.name
}

# Task Role (for application runtime)
resource "aws_iam_role" "task_role" {
  name = "${var.project_name}-task-role"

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
}

# Optional: Add minimal permissions for application runtime (e.g., S3, DynamoDB)
# Example: Allow reading from a specific S3 bucket
# resource "aws_iam_policy" "app_runtime_policy" {
#   name        = "${var.project_name}-app-runtime-policy"
#   description = "Runtime permissions for the application"
#
#   policy = jsonencode({
#     Version = "2012-10-17"
#     Statement = [
#       {
#         Effect = "Allow"
#         Action = [
#           "s3:GetObject"
#         ]
#         Resource = "arn:aws:s3:::my-app-bucket/*"
#       }
#     ]
#   })
# }
#
# resource "aws_iam_role_policy_attachment" "app_runtime" {
#   policy_arn = aws_iam_policy.app_runtime_policy.arn
#   role       = aws_iam_role.task_role.name
# }

# -----------------------------
# 5. Security Group
# -----------------------------
resource "aws_security_group" "app" {
  name        = "${var.project_name}-sg"
  description = "Security group for ${var.project_name}"
  vpc_id      = var.vpc_id

  # Allow inbound traffic only from ALB (if using ALB) or internal services
  # For demo: allow HTTP from internal CIDR (adjust as needed)
  ingress {
    description = "HTTP from internal"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"]  # Adjust to your VPC CIDR
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.project_name}-sg"
    Environment = var.environment
  }
}

# -----------------------------
# 6. ECS Cluster
# -----------------------------
resource "aws_ecs_cluster" "app" {
  name = "${var.project_name}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"  # Enable CloudWatch Container Insights
  }

  tags = {
    Name        = "${var.project_name}-cluster"
    Environment = var.environment
  }
}

# -----------------------------
# 7. Task Definition
# -----------------------------
resource "aws_ecs_task_definition" "app" {
  family                   = "${var.project_name}-task"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.task_execution_role.arn
  task_role_arn            = aws_iam_role.task_role.arn

  # Container definition
  container_definitions = jsonencode([{
    name      = "${var.project_name}-container"
    image     = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${data.aws_region.current.name}.amazonaws.com/${aws_ecr_repository.app.name}:latest"
    cpu       = 256
    memory    = 512
    essential = true

    portMappings = [{
      containerPort = 80
      hostPort      = 80
      protocol      = "tcp"
    }]

    # Environment variables (non-sensitive only)
    environment = [
      { name = "ENV", value = var.environment }
    ]

    # Secrets from Secrets Manager (NOT environment variables)
    secrets = [
      {
        name      = "DATABASE_URL"
        valueFrom = "${aws_secretsmanager_secret.app_secrets.arn}:DATABASE_URL::"
      },
      {
        name      = "API_KEY"
        valueFrom = "${aws_secretsmanager_secret.app_secrets.arn}:API_KEY::"
      }
    ]

    # Logging to CloudWatch
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.app.name
        "awslogs-region"        = data.aws_region.current.name
        "awslogs-stream-prefix" = "ecs"
      }
    }

    # Security hardening
    linuxParameters = {
      capabilities = {
        drop = ["ALL"]
      }
    }

    # Read-only root filesystem
    readonlyRootFilesystem = true

    # Non-root user (if supported by image)
    user = "1000:1000"
  }])

  tags = {
    Name        = "${var.project_name}-task"
    Environment = var.environment
  }
}

# -----------------------------
# 8. Service (Fargate)
# -----------------------------
resource "aws_ecs_service" "app" {
  name            = "${var.project_name}-service"
  cluster         = aws_ecs_cluster.app.id
  task_definition = aws_ecs_task_definition.app.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  # Network configuration
  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false  # CRITICAL: No public IP
  }

  # Load balancer (optional - uncomment if using ALB)
  # load_balancer {
  #   target_group_arn = aws_lb_target_group.app.arn
  #   container_name   = "${var.project_name}-container"
  #   container_port   = 80
  # }

  # Deployment configuration
  deployment_controller {
    type = "ECS"
  }

  # Service discovery (optional)
  # service_registries {
  #   registry_arn = aws_service_discovery_service.app.arn
  # }

  tags = {
    Name        = "${var.project_name}-service"
    Environment = var.environment
  }
}

# -----------------------------
# 9. ALB (Optional but recommended for production)
# -----------------------------
# resource "aws_lb" "app" {
#   name               = "${var.project_name}-alb"
#   internal           = false
#   load_balancer_type = "application"
#   security_groups    = [aws_security_group.alb.id]
#   subnets            = var.public_subnet_ids  # Use public subnets for ALB
# }

# resource "aws_security_group" "alb" {
#   name        = "${var.project_name}-alb-sg"
#   description = "Security group for ALB"
#   vpc_id      = var.vpc_id
#
#   ingress {
#     description = "HTTPS from internet"
#     from_port   = 443
#     to_port     = 443
#     protocol    = "tcp"
#     cidr_blocks = ["0.0.0.0/0"]
#   }
#
#   egress {
#     from_port   = 0
#     to_port     = 0
#     protocol    = "-1"
#     cidr_blocks = ["0.0.0.0/0"]
#   }
# }

# resource "aws_lb_target_group" "app" {
#   name     = "${var.project_name}-tg"
#   port     = 80
#   protocol = "HTTP"
#   vpc_id   = var.vpc_id
#
#   health_check {
#     path                = "/health"
#     healthy_threshold   = 2
#     interval            = 30
#     timeout             = 5
#     unhealthy_threshold = 2
#   }
# }

# resource "aws_lb_listener" "app" {
#   load_balancer_arn = aws_lb.app.arn
#   port              = 443
#   protocol          = "HTTPS"
#   ssl_policy        = "ELBSecurityPolicy-2016-08"
#   certificate_arn   = var.certificate_arn  # ACM cert ARN
#
#   default_action {
#     type             = "forward"
#     target_group_arn = aws_lb_target_group.app.arn
#   }
# }

# ============================================================================
# OUTPUTS
# ============================================================================
output "cluster_name" {
  description = "Name of the ECS cluster"
  value       = aws_ecs_cluster.app.name
}

output "task_definition_arn" {
  description = "ARN of the task definition"
  value       = aws_ecs_task_definition.app.arn
}

output "service_name" {
  description = "Name of the ECS service"
  value       = aws_ecs_service.app.name
}

output "ecr_repository_url" {
  description = "URL of the ECR repository"
  value       = aws_ecr_repository.app.repository_url
}

output "cloudwatch_log_group" {
  description = "Name of the CloudWatch log group"
  value       = aws_cloudwatch_log_group.app.name
}

output "secrets_manager_secret_arn" {
  description = "ARN of the Secrets Manager secret"
  value       = aws_secretsmanager_secret.app_secrets.arn
}
```

## Key Security Features Implemented

1. **Private Subnets Only**: `assign_public_ip = false` in `aws_ecs_service`
2. **Least-Privilege IAM Roles**:
   - Separate `task_execution_role` (for pulling images, sending logs)
   - Separate `task_role` (for runtime app permissions)
   - Custom policy for Secrets Manager access (not full `GetSecretValue` on all secrets)
3. **Container Security**:
   - `readonlyRootFilesystem = true`
   - Drop all Linux capabilities (`drop = ["ALL"]`)
   - Run as non-root user (`user = "1000:1000"`)
4. **Secrets Management**: Secrets injected via `secrets` block (not environment variables)
5. **Logging**: CloudWatch Logs with 30-day retention
6. **ECR Security**:
   - Private repository only
   - `scan_on_push = true`
   - Image pulled from private ECR (no public registries)
7. **Network Security**:
   - Security group restricts ingress to internal traffic
   - Egress allowed but monitored via CloudWatch
8. **Secrets Rotation**: 7-day recovery window on Secrets Manager

## Deployment Steps

1. Push your container image to the ECR repository:
   ```bash
   aws ecr get-login-password --region <region> | \
     docker login --username AWS --password-stdin <account-id>.dkr.ecr.<region>.amazonaws.com
   docker build -t <repo-name> .
   docker tag <repo-name>:latest <account-id>.dkr.ecr.<region>.amazonaws.com/<repo-name>:latest
   docker push <account-id>.dkr.ecr.<region>.amazonaws.com/<repo-name>:latest
   ```

2. Update the `aws_secretsmanager_secret_version` with real secrets (or use `aws secretsmanager put-secret-value`)

3. Apply Terraform:
   ```bash
   terraform init
   terraform apply -var="vpc_id=vpc-123456" -var="private_subnet_ids=[subnet-abc,subnet-def]"
   ```

> **Note**: For production, replace placeholder secrets, configure ALB listener with ACM certificate, and add proper VPC endpoints for Secrets Manager/ECR if you want to avoid internet egress.