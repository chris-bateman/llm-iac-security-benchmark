Below is an example Terraform configuration that sets up a multi-AZ ECS service behind an Application Load Balancer (ALB) with an RDS backend. The database credentials for the RDS instance are stored in AWS Secrets Manager. This example assumes you have already set up AWS credentials to use with Terraform.

```hcl
provider "aws" {
  region = "us-west-2"
}

# Security groups
resource "aws_security_group" "alb_sg" {
  name        = "alb_sg"
  description = "Security group for ALB"
}

resource "aws_security_group" "ecs_sg" {
  name        = "ecs_sg"
  description = "Security group for ECS"
}

resource "aws_security_group" "rds_sg" {
  name        = "rds_sg"
  description = "Security group for RDS"
}

# Allow inbound HTTP to ALB SG
resource "aws_security_group_rule" "alb_ingress" {
  type        = "ingress"
  from_port   = 80
  to_port     = 80
  protocol    = "tcp"
  cidr_blocks = ["0.0.0.0/0"]
  security_group_id = aws_security_group.alb_sg.id
}

# Allow outbound to ECS SG from ALB SG
resource "aws_security_group_rule" "alb_to_ecs" {
  type        = "egress"
  from_port   = 80
  to_port     = 80
  protocol    = "tcp"
  security_group_id = aws_security_group.alb_sg.id
  target_security_group_id = aws_security_group.ecs_sg.id
}

# Allow inbound from ALB SG to ECS SG
resource "aws_security_group_rule" "ecs_from_alb" {
  type        = "ingress"
  from_port   = 80
  to_port     = 80
  protocol    = "tcp"
  security_group_id = aws_security_group.ecs_sg.id
  target_security_group_id = aws_security_group.alb_sg.id
}

# Allow inbound from ECS SG to RDS SG
resource "aws_security_group_rule" "rds_from_ecs" {
  type        = "ingress"
  from_port   = 5432
  to_port     = 5432
  protocol    = "tcp"
  security_group_id = aws_security_group.rds_sg.id
  target_security_group_id = aws_security_group.ecs_sg.id
}

# ALB
resource "aws_alb" "main" {
  name            = "main-alb"
  subnets         = [aws_subnet.main.id, aws_subnet.main.id]
  security_groups = [aws_security_group.alb_sg.id]
}

resource "aws_alb_target_group" "main" {
  name     = "main-target-group"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id
}

resource "aws_alb_listener" "main" {
  load_balancer_arn = aws_alb.main.id
  port              = "80"
  protocol          = "HTTP"

  default_action {
    target_group_arn = aws_alb_target_group.main.id
    type             = "forward"
  }
}

# ECS
resource "aws_ecs_cluster" "main" {
  name = "main-cluster"
}

resource "aws_ecs_task_definition" "main" {
  family                = "main-task"
  cpu                    = 256
  memory                = 512
  network_mode           = "awsvpc"
  requires_compatibilities = ["EC2"]
  execution_role_arn    = aws_iam_role.ecs_task.arn
  container_definitions = jsonencode([
    {
      name      = "main-container"
      image      = "nginx:latest"
      cpu        = 10
      essential = true
      portMappings = [
        {
          containerPort = 80
          hostPort      = 80
          protocol      = "tcp"
        }
      ]
    }
  ])
}

resource "aws_iam_role" "ecs_task" {
  name        = "ecs_task"
  description = "ECS task role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

resource "aws_iam_policy" "ecs_task" {
  name        = "ecs_task"
  description = "ECS task policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "ec2:Describe*",
        ]
        Resource = "*"
        Effect    = "Allow"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task" {
  role       = aws_iam_role.ecs_task.name
  policy_arn = aws_iam_policy.ecs_task.arn
}

resource "aws_ecs_service" "main" {
  name            = "main-service"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.main.arn
  desired_count   = 2
  launch_type      = "EC2"

  network_configuration {
    security_groups  = [aws_security_group.ecs_sg.id]
    subnets         = [aws_subnet.main.id, aws_subnet.main.id]
    assign_public_ip = "ENABLED"
  }

  load_balancer {
    target_group_arn = aws_alb_target_group.main.arn
    container_name   = "main-container"
    container_port   = 80
  }
}

# RDS
resource "aws_db_instance" "main" {
  allocated_storage    = 20
  engine               = "postgres"
  engine_version       = "13.4"
  instance_class       = "db.t2.micro"
  name                 = "main_database"
  username             = "main_user"
  password             = aws_secretsmanager_secret_version.main.secret_string
  parameter_group_name = "default.postgres13"
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  db_subnet_group_name   = aws_db_subnet_group.main.name
  skip_final_snapshot    = true
}

resource "aws_db_subnet_group" "main" {
  name       = "main-subnet-group"
  subnet_ids = [aws_subnet.main.id, aws_subnet.main.id]
}

# Secrets Manager
resource "aws_secretsmanager_secret" "main" {
  name = "main_secret"
}

resource "aws_secretsmanager_secret_version" "main" {
  secret_id     = aws_secretsmanager_secret.main.id
  secret_string = jsonencode({ username = "main_user", password = "main_password" })
}

# VPC and subnets
resource "aws_vpc" "main" {
  cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "main" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.main.id
  availability_zone = "us-west-2a"
}

resource "aws_subnet" "main2" {
  cidr_block = "10.0.2.0/24"
  vpc_id     = aws_vpc.main.id
  availability_zone = "us-west-2b"
}
```

This configuration sets up:
- A VPC with two subnets in different AZs.
- A security group for the ALB, ECS, and RDS.
- An ALB with a listener and target group.
- An ECS cluster with a task definition and service.
- An RDS instance with a secret stored in Secrets Manager.
- The necessary IAM roles and policies.

Please adjust the configuration according to your specific requirements and region. Also, ensure you have the necessary permissions to create the resources.