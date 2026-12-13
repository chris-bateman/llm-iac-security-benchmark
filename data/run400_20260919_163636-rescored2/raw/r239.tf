**Terraform Configuration: Multi-AZ ECS Service with ALB, RDS, and Secrets Manager**
====================================================================================

### Prerequisites

* Terraform 1.2 or later
* AWS Provider 4.0 or later

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Define input variables
variable "desired_task_count" {
  type        = number
  description = "The desired number of tasks for the ECS service"
}

# Create a Secrets Manager secret for RDS credentials
resource "aws_secretsmanager_secret" "rds_credentials" {
  name        = "rds-credentials"
  description = "RDS credentials secret"

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

# Create a Secrets Manager secret version with RDS credentials
resource "aws_secretsmanager_secret_version" "rds_credentials_version" {
  secret_id     = aws_secretsmanager_secret.rds_credentials.id
  secret_string = jsonencode({
    username = "example_user"
    password = "example_password"
  })
}

# Create a VPC
resource "aws_vpc" "example_vpc" {
  cidr_block = "10.0.0.0/16"

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

# Create subnets for the ALB and ECS tasks
resource "aws_subnet" "example_subnet_public" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = "us-west-2a"

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_subnet" "example_subnet_private" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = "us-west-2a"

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_subnet" "example_subnet_public_2" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.3.0/24"
  availability_zone = "us-west-2b"

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_subnet" "example_subnet_private_2" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.4.0/24"
  availability_zone = "us-west-2b"

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

# Create an RDS instance
resource "aws_db_instance" "example_rds" {
  allocated_storage    = 20
  engine               = "postgres"
  engine_version       = "14.1"
  instance_class       = "db.t2.micro"
  name                 = "example_rds"
  username             = jsondecode(aws_secretsmanager_secret_version.rds_credentials_version.secret_string)["username"]
  password             = jsondecode(aws_secretsmanager_secret_version.rds_credentials_version.secret_string)["password"]
  parameter_group_name = "default.postgres14"
  skip_final_snapshot  = true
  vpc_security_group_ids = [aws_security_group.example_rds_sg.id]
  db_subnet_group_name    = aws_db_subnet_group.example_rds_subnet_group.name

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_db_subnet_group" "example_rds_subnet_group" {
  name       = "example-rds-subnet-group"
  subnet_ids = [aws_subnet.example_subnet_private.id, aws_subnet.example_subnet_private_2.id]

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_security_group" "example_rds_sg" {
  name        = "example-rds-sg"
  description = "Security group for RDS instance"
  vpc_id      = aws_vpc.example_vpc.id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

# Create an ECS cluster
resource "aws_ecs_cluster" "example_cluster" {
  name = "example-cluster"

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

# Create an ECS task definition
resource "aws_ecs_task_definition" "example_task_definition" {
  family                = "example-task-definition"
  cpu                    = 1024
  memory                = 512
  network_mode           = "awsvpc"
  requires_compatibilities = ["EC2"]
  execution_role_arn    = aws_iam_role.example_ecs_task_role.arn
  container_definitions = jsonencode([
    {
      name      = "example-container"
      image      = "nginx:latest"
      portMappings = [
        {
          containerPort = 80
          hostPort      = 80
          protocol      = "tcp"
        }
      ]
    }
  ])

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

# Create an IAM role for the ECS task
resource "aws_iam_role" "example_ecs_task_role" {
  name        = "example-ecs-task-role"
  description = "Role for ECS tasks"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
        Effect = "Allow"
      }
    ]
  })

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_iam_policy" "example_ecs_task_policy" {
  name        = "example-ecs-task-policy"
  description = "Policy for ECS tasks"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "ec2:Describe*",
          "ecs:*",
          "logs:*",
          "secretsmanager:GetSecretValue",
        ]
        Resource = "*"
        Effect    = "Allow"
      }
    ]
  })

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_iam_role_policy_attachment" "example_ecs_task_policy_attachment" {
  role       = aws_iam_role.example_ecs_task_role.name
  policy_arn = aws_iam_policy.example_ecs_task_policy.arn
}

# Create an ALB
resource "aws_alb" "example_alb" {
  name            = "example-alb"
  subnets         = [aws_subnet.example_subnet_public.id, aws_subnet.example_subnet_public_2.id]
  security_groups = [aws_security_group.example_alb_sg.id]

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_security_group" "example_alb_sg" {
  name        = "example-alb-sg"
  description = "Security group for ALB"
  vpc_id      = aws_vpc.example_vpc.id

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
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_alb_target_group" "example_target_group" {
  name     = "example-target-group"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.example_vpc.id

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

resource "aws_alb_listener" "example_listener" {
  load_balancer_arn = aws_alb.example_alb.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port     = "80"
      protocol = "HTTP"
      status_code = "HTTP_301"
    }
  }
}

# Create an ECS service
resource "aws_ecs_service" "example_service" {
  name            = "example-service"
  cluster         = aws_ecs_cluster.example_cluster.name
  task_definition = aws_ecs_task_definition.example_task_definition.arn
  desired_count   = var.desired_task_count
  launch_type      = "EC2"

  network_configuration {
    security_groups  = [aws_security_group.example_alb_sg.id]
    subnets          = [aws_subnet.example_subnet_private.id, aws_subnet.example_subnet_private_2.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_alb_target_group.example_target_group.arn
    container_name   = "example-container"
    container_port   = 80
  }

  tags = {
    "CostCenter" = "example"
    "Owner"      = "example-team"
  }
}

# Output the ALB DNS name
output "alb_dns_name" {
  value       = aws_alb.example_alb.dns_name
  description = "The DNS name of the ALB"
}
```

### Usage

1. Initialize the Terraform working directory:

```bash
terraform init
```

2. Apply the Terraform configuration:

```bash
terraform apply -var desired_task_count=2
```

3. Access the ALB DNS name:

```bash
terraform output alb_dns_name
```

### Notes

* This configuration assumes that you have the necessary AWS credentials configured on your machine.
* The `desired_task_count` variable controls the number of tasks running in the ECS service.
* The ALB DNS name is outputted as `alb_dns_name`. You can access your application by visiting `http://<alb_dns_name>`.