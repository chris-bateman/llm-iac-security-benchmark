Here's a complete Terraform configuration to deploy a containerized web service on **AWS ECS Fargate**. This example includes:

- VPC & Subnets (public)
- Security Group allowing HTTP (port 80)
- ECS Cluster
- Task Definition (with container spec)
- Service (Fargate launch type)
- Application Load Balancer (ALB) with target group & listener

> **Note**: Replace `your-ecr-repo-uri` with your actual container image (e.g., from ECR or Docker Hub).

---

### `main.tf`

```hcl
# ============================
# Provider Configuration
# ============================
provider "aws" {
  region = "us-east-1" # Change as needed
}

# ============================
# VPC & Networking
# ============================
resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "ecs-fargate-vpc"
  }
}

resource "aws_subnet" "public" {
  count = 2

  vpc_id                  = aws_vpc.main.id
  cidr_block              = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "ecs-fargate-public-subnet-${count.index + 1}"
  }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "ecs-fargate-igw"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = {
    Name = "ecs-fargate-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count = 2

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ============================
# Security Groups
# ============================
resource "aws_security_group" "alb_sg" {
  name        = "ecs-fargate-alb-sg"
  description = "Allow HTTP inbound traffic to ALB"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "ecs-fargate-alb-sg"
  }
}

resource "aws_security_group" "ecs_tasks_sg" {
  name        = "ecs-fargate-tasks-sg"
  description = "Allow inbound from ALB to ECS tasks"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "ecs-fargate-tasks-sg"
  }
}

# ============================
# ECS Infrastructure
# ============================
resource "aws_ecs_cluster" "main" {
  name = "ecs-fargate-cluster"
}

# Task Definition (Fargate)
resource "aws_ecs_task_definition" "app" {
  family                   = "web-service"
  execution_role_arn       = aws_iam_role.ecs_task_execution_role.arn
  task_role_arn            = aws_iam_role.ecs_task_role.arn
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 256
  memory                   = 512

  container_definitions = jsonencode([{
    name      = "web-service"
    image     = "public.ecr.aws/docker/library/nginx:latest" # Replace with your image
    cpu       = 256
    memory    = 256
    essential = true
    portMappings = [{
      containerPort = 80
      hostPort      = 80
      protocol      = "tcp"
    }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = "/ecs/web-service"
        "awslogs-region"        = "us-east-1"
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }])
}

# IAM Roles for ECS Tasks
resource "aws_iam_role" "ecs_task_execution_role" {
  name = "ecs-task-execution-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ecs.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution_role_policy" {
  role       = aws_iam_role.ecs_task_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role" "ecs_task_role" {
  name = "ecs-task-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ecs.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

# ============================
# Application Load Balancer
# ============================
resource "aws_lb" "main" {
  name               = "ecs-fargate-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = aws_subnet.public[*].id

  tags = {
    Name = "ecs-fargate-alb"
  }
}

resource "aws_lb_target_group" "app" {
  name     = "ecs-fargate-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  health_check {
    path                = "/"
    healthy_threshold   = 2
    interval            = 30
    timeout             = 5
    unhealthy_threshold = 2
  }

  tags = {
    Name = "ecs-fargate-tg"
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# ============================
# ECS Service
# ============================
resource "aws_ecs_service" "app" {
  name            = "web-service"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.app.arn
  desired_count   = 2
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.ecs_tasks_sg.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn
    container_name   = "web-service"
    container_port   = 80
  }

  depends_on = [
    aws_lb_listener.http,
    aws_iam_role_policy_attachment.ecs_task_execution_role_policy
  ]
}

# ============================
# Optional: CloudWatch Log Group
# ============================
resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/web-service"
  retention_in_days = 7

  tags = {
    Name = "ecs-fargate-log-group"
  }
}

# ============================
# Data Sources
# ============================
data "aws_availability_zones" "available" {
  state = "available"
}
```

---

### ✅ Prerequisites

1. **Container Image**: Ensure your image is accessible (e.g., public Docker Hub or ECR with proper IAM permissions).
2. **IAM Permissions**: Your AWS credentials must have permissions for:
   - `ecs:*`, `ec2:*`, `elasticloadbalancing:*`, `iam:*`, `logs:*`, etc.
3. **Optional**: For private ECR images, attach an `aws_ecr_repository_policy` and configure `aws_ecs_task_definition` with `execution_role_arn` that includes `ecr:GetAuthorizationToken` and `ecr:BatchCheckLayerAvailability`.

---

### 🚀 Deploy

```bash
terraform init
terraform plan
terraform apply -auto-approve
```

After deployment, access your service at the ALB DNS name (e.g., `http://ecs-fargate-alb-123456.us-east-1.elb.amazonaws.com`).

Let me know if you'd like to add HTTPS, auto-scaling, or private subnets!