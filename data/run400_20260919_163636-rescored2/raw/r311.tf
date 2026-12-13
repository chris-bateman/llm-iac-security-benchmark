Great request — here’s a clean, reusable Terraform configuration for an **ECS Fargate web service** with:

- consistent naming
- descriptive tagging (cost allocation + ownership)
- task CPU/memory parameterized as variables
- service name exposed as output

You can copy this as three files.

```hcl
# ==========================================
# versions.tf
# ==========================================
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
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
    }
  }
}

# ==========================================
# variables.tf
# ==========================================
variable "aws_region" {
  description = "AWS region to deploy resources into."
  type        = string
  default     = "eu-west-1"
}

variable "project" {
  description = "Project/application name used in resource naming and tagging."
  type        = string
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)."
  type        = string
}

variable "owner" {
  description = "Owning team or individual."
  type        = string
}

variable "cost_center" {
  description = "Cost center for allocation/tagging."
  type        = string
}

variable "service_name" {
  description = "Logical service name suffix."
  type        = string
  default     = "web"
}

variable "vpc_id" {
  description = "VPC ID where ECS/ALB resources will be deployed."
  type        = string
}

variable "subnet_ids" {
  description = "Subnet IDs for ALB and ECS tasks (typically public subnets for this simple example)."
  type        = list(string)
}

variable "container_image" {
  description = "Container image URI (e.g. public ECR, private ECR, Docker Hub)."
  type        = string
}

variable "container_port" {
  description = "Container port exposed by the web app."
  type        = number
  default     = 80
}

variable "desired_count" {
  description = "Number of ECS tasks to run."
  type        = number
  default     = 2
}

variable "task_cpu" {
  description = "Task CPU units for Fargate (e.g., 256, 512, 1024...)."
  type        = number
  default     = 256
}

variable "task_memory" {
  description = "Task memory (MiB) for Fargate (e.g., 512, 1024, 2048...)."
  type        = number
  default     = 512
}

variable "assign_public_ip" {
  description = "Whether to assign public IP to ECS tasks."
  type        = bool
  default     = true
}

variable "health_check_path" {
  description = "ALB target group health check path."
  type        = string
  default     = "/"
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention period."
  type        = number
  default     = 30
}

# ==========================================
# main.tf
# ==========================================
locals {
  name_prefix    = "${var.project}-${var.environment}"
  service_full   = "${local.name_prefix}-${var.service_name}"
  container_name = "${local.service_full}-container"
}

# ECS Cluster
resource "aws_ecs_cluster" "this" {
  name = "${local.name_prefix}-ecs-cluster"

  tags = {
    Name = "${local.name_prefix}-ecs-cluster"
  }
}

# CloudWatch Logs for container
resource "aws_cloudwatch_log_group" "this" {
  name              = "/ecs/${local.service_full}"
  retention_in_days = var.log_retention_days

  tags = {
    Name = "${local.service_full}-logs"
  }
}

# IAM role: ECS task execution role
data "aws_iam_policy_document" "ecs_task_execution_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ecs_task_execution" {
  name               = "${local.service_full}-exec-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_execution_assume_role.json

  tags = {
    Name = "${local.service_full}-exec-role"
  }
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Optional app task role (attach app-specific policies as needed)
resource "aws_iam_role" "ecs_task" {
  name               = "${local.service_full}-task-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_task_execution_assume_role.json

  tags = {
    Name = "${local.service_full}-task-role"
  }
}

# Security group for ALB
resource "aws_security_group" "alb" {
  name        = "${local.service_full}-alb-sg"
  description = "ALB security group for ${local.service_full}"
  vpc_id      = var.vpc_id

  ingress {
    description = "Allow HTTP from Internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${local.service_full}-alb-sg"
  }
}

# Security group for ECS tasks
resource "aws_security_group" "ecs_tasks" {
  name        = "${local.service_full}-tasks-sg"
  description = "ECS task security group for ${local.service_full}"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Allow traffic from ALB to container port"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${local.service_full}-tasks-sg"
  }
}

# ALB
resource "aws_lb" "this" {
  name               = substr("${local.service_full}-alb", 0, 32)
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.subnet_ids

  tags = {
    Name = "${local.service_full}-alb"
  }
}

resource "aws_lb_target_group" "this" {
  name        = substr("${local.service_full}-tg", 0, 32)
  port        = var.container_port
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = var.vpc_id

  health_check {
    path                = var.health_check_path
    matcher             = "200-399"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = {
    Name = "${local.service_full}-tg"
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }

  tags = {
    Name = "${local.service_full}-listener-http"
  }
}

# ECS Task Definition
resource "aws_ecs_task_definition" "this" {
  family                   = "${local.service_full}-task"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_cpu)
  memory                   = tostring(var.task_memory)
  execution_role_arn       = aws_iam_role.ecs_task_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  container_definitions = jsonencode([
    {
      name      = local.container_name
      image     = var.container_image
      essential = true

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
          awslogs-group         = aws_cloudwatch_log_group.this.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "ecs"
        }
      }
    }
  ])

  tags = {
    Name = "${local.service_full}-taskdef"
  }
}

# ECS Service
resource "aws_ecs_service" "this" {
  name            = "${local.service_full}-svc"
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.this.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = var.subnet_ids
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = var.assign_public_ip
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.this.arn
    container_name   = local.container_name
    container_port   = var.container_port
  }

  depends_on = [aws_lb_listener.http]

  tags = {
    Name = "${local.service_full}-svc"
  }
}

# ==========================================
# outputs.tf
# ==========================================
output "ecs_service_name" {
  description = "Name of the ECS service."
  value       = aws_ecs_service.this.name
}

output "alb_dns_name" {
  description = "Public DNS name of the Application Load Balancer."
  value       = aws_lb.this.dns_name
}
```

Example `terraform.tfvars`:

```hcl
project         = "acme-shop"
environment     = "dev"
owner           = "platform-team"
cost_center     = "cc-1234"
vpc_id          = "vpc-xxxxxxxx"
subnet_ids      = ["subnet-aaaa", "subnet-bbbb"]
container_image = "nginx:latest"
task_cpu        = 256
task_memory     = 512
```

If you want, I can also provide this as a **reusable module** (`modules/ecs-fargate-web`) with a root example.