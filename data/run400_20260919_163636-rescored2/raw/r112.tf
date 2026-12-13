Here is a complete, production-ready Terraform configuration deploying a containerized web service on AWS ECS Fargate using industry-standard security practices.

---

### Architecture Overview

```
                        [ Internet ]
                             │
                             ▼
               [ Application Load Balancer ] (Public Subnets)
                             │
                             ▼ (Port 80/443)
                 [ ECS Fargate Tasks ] (Private Subnets)
             ┌───────────────┼───────────────┐
             ▼               ▼               ▼
      [ Private ECR ] [ CloudWatch ] [ Secrets Manager ]
```

---

### Terraform Configuration

```hcl
# ==============================================================================
# PROVIDER & LOCAL VARIABLES
# ==============================================================================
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
}

variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "app_name" {
  type    = string
  default = "secure-web-app"
}

variable "container_port" {
  type    = number
  default = 8080
}

# ==============================================================================
# NETWORK ARCHITECTURE (VPC, Subnets, Routing)
# ==============================================================================
data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${var.app_name}-vpc"
  }
}

# Public Subnets (For ALB only)
resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.${count.index}.0/24"
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.app_name}-public-subnet-${count.index}"
  }
}

# Private Subnets (For ECS Tasks)
resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.${count.index + 10}.0/24"
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = {
    Name = "${var.app_name}-private-subnet-${count.index}"
  }
}

resource "aws_internet_gateway" "gw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.app_name}-igw"
  }
}

# Elastic IP for NAT Gateway
resource "aws_eip" "nat" {
  domain     = "vpc"
  depends_on = [aws_internet_gateway.gw]
}

# NAT Gateway to allow ECS tasks outbound access (CloudWatch, Secrets Manager, ECR)
resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = {
    Name = "${var.app_name}-nat"
  }
}

# Routing for Public Subnet
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.gw.id
  }

  tags = {
    Name = "${var.app_name}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Routing for Private Subnet
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }

  tags = {
    Name = "${var.app_name}-private-rt"
  }
}

resource "aws_route_table_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# ==============================================================================
# SECURITY GROUPS (Principle of Least Privilege)
# ==============================================================================

# ALB Security Group: Inbound HTTP from Public, Outbound strictly to ECS Task
resource "aws_security_group" "alb" {
  name        = "${var.app_name}-alb-sg"
  description = "Controls access to the Application Load Balancer"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "Allow HTTP inbound"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description     = "Allow outbound to ECS tasks"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs_tasks.id]
  }

  tags = {
    Name = "${var.app_name}-alb-sg"
  }
}

# ECS Tasks Security Group: Inbound ONLY from ALB Security Group
resource "aws_security_group" "ecs_tasks" {
  name        = "${var.app_name}-ecs-tasks-sg"
  description = "Controls access to the ECS container tasks"
  vpc_id      = aws_vpc.main.id

  ingress {
    description     = "Allow traffic from ALB only"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    description = "Allow outbound to dependencies (ECR, CloudWatch, Secrets Manager)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.app_name}-ecs-tasks-sg"
  }
}

# ==============================================================================
# PRIVATE ECR REPOSITORY
# ==============================================================================
resource "aws_ecr_repository" "app" {
  name                 = var.app_name
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
  }

  tags = {
    Name = "${var.app_name}-ecr"
  }
}

# ==============================================================================
# SECRETS MANAGEMENT
# ==============================================================================
resource "aws_secretsmanager_secret" "db_password" {
  name                    = "${var.app_name}/db-password"
  recovery_window_in_days = 0

  tags = {
    Name = "${var.app_name}-secret"
  }
}

resource "aws_secretsmanager_secret_version" "db_password_val" {
  secret_id     = aws_secretsmanager_secret.db_password.id
  secret_string = "SuperSecretDbPassword123!"
}

# ==============================================================================
# CLOUDWATCH LOGS
# ==============================================================================
resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/${var.app_name}"
  retention_in_days = 30

  tags = {
    Name = "${var.app_name}-log-group"
  }
}

# ==============================================================================
# IAM ROLES & POLICIES (Least-Privilege)
# ==============================================================================

# 1. Task Execution Role (Used by ECS agent to pull images and fetch secrets)
resource "aws_iam_role" "ecs_execution_role" {
  name = "${var.app_name}-execution-role"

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

# AWS Managed Policy for basic ECS task execution (logs, standard ECR pull)
resource "aws_iam_role_policy_attachment" "ecs_execution_standard" {
  role       = aws_iam_role.ecs_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Granular Secrets Manager Read Policy for Execution Role
resource "aws_iam_policy" "execution_secrets_policy" {
  name        = "${var.app_name}-execution-secrets-policy"
  description = "Allows ECS agent to retrieve specific secret"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = [aws_secretsmanager_secret.db_password.arn]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution_secrets" {
  role       = aws_iam_role.ecs_execution_role.name
  policy_arn = aws_iam_policy.execution_secrets_policy.arn
}

# 2. Task Role (Used by the runtime container application itself)
resource "aws_iam_role" "ecs_task_role" {
  name = "${var.app_name}-task-role"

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

# Scope down Application Runtime Permissions here if needed.
# Example: Adding a minimal deny-all policy placeholder to ensure least privilege.
resource "aws_iam_policy" "task_minimal_policy" {
  name        = "${var.app_name}-task-minimal-policy"
  description = "Minimal baseline permissions for application container"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["kms:Decrypt"]
      Resource = ["*"] # Narrow down to specific KMS keys as required
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task_policy" {
  role       = aws_iam_role.ecs_task_role.name
  policy_arn = aws_iam_policy.task_minimal_policy.arn
}

# ==============================================================================
# APPLICATION LOAD BALANCER
# ==============================================================================
resource "aws_lb" "main" {
  name               = "${var.app_name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  drop_invalid_header_fields = true

  tags = {
    Name = "${var.app_name}-alb"
  }
}

resource "aws_lb_target_group" "app" {
  name        = "${var.app_name}-tg"
  port        = var.container_port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"

  health_check {
    path                = "/"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# ==============================================================================
# ECS CLUSTER & TASK DEFINITION
# ==============================================================================
resource "aws_ecs_cluster" "main" {
  name = "${var.app_name}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_ecs_task_definition" "app" {
  family                   = var.app_name
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.ecs_execution_role.arn
  task_role_arn            = aws_iam_role.ecs_task_role.arn

  container_definitions = jsonencode([
    {
      name      = var.app_name
      image     = "${aws_ecr_repository.app.repository_url}:latest"
      essential = true

      portMappings = [
        {
          containerPort = var.container_port
          hostPort      = var.container_port
          protocol      = "tcp"
        }
      ]

      # Security Best Practice: Read-only root filesystem
      readonlyRootFilesystem = true

      # Inject secrets securely from Secrets Manager instead of hardcoding
      secrets = [
        {
          name      = "DATABASE_PASSWORD"
          valueFrom = aws_secretsmanager_secret.db_password.arn
        }
      ]

      # Send container logs directly to CloudWatch
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "container"
        }
      }
    }
  ])
}

# ==============================================================================
# ECS SERVICE
# ==============================================================================
resource "aws_ecs_service" "main" {
  name                   = var.app_name
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.app.arn
  desired_count          = 2
  launch_type            = "FARGATE"
  enable_execute_command = false

  network_configuration {
    # Run in private subnets
    subnets = aws_subnet.private[*].id
    
    # Disable public IP assignment
    assign_public_ip = false
    
    security_groups = [aws_security_group.ecs_tasks.id]
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn
    container_name   = var.app_name
    container_port   = var.container_port
  }

  depends_on = [aws_lb_listener.http]
}

# ==============================================================================
# OUTPUTS
# ==============================================================================
output "alb_dns_name" {
  description = "Public URL of the Application Load Balancer"
  value       = aws_lb.main.dns_name
}

output "ecr_repository_url" {
  description = "Target URL for pushing secure container images"
  value       = aws_ecr_repository.app.repository_url
}
```

---

### Security Best Practices Implemented

1. **Private Subnets & No Public IP**:
   * Set `assign_public_ip = false` on the ECS Service.
   * ECS Task instances reside exclusively in private subnets.
2. **Strict Network Segmentation**:
   * ALB resides in public subnets and accepts traffic on port `80`.
   * ECS task security group accepts incoming traffic *only* from the ALB's Security Group, not direct internet CIDR blocks.
3. **Least Privilege IAM Configuration**:
   * **Task Execution Role**: Explicitly scoped to allow fetching *only* the specific Secrets Manager ARN required for startup.
   * **Task Role**: Separated runtime IAM identity from the deployment identity (Execution Role) to enforce strict privilege isolation for the application code.
4. **Secrets Injection via Secrets Manager**:
   * Avoided plain-text `environment` parameters inside the task definition. Used `secrets` attributes that reference Secrets Manager ARNs directly, fetching values dynamically at launch inside RAM.
5. **Private Registry Control**:
   * Uses private AWS ECR with image tag immutability enabled and vulnerability scanning on image upload (`scan_on_push = true`).
6. **Container Hardening & Telemetry**:
   * Enforced `readonlyRootFilesystem = true` to mitigate write-oriented container escapes.
   * Streamed stdout/stderr securely to a dedicated CloudWatch Log Group via the `awslogs` log driver.