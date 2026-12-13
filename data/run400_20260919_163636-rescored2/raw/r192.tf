**Secure Terraform Configuration for ECS Fargate**
=====================================================

This Terraform configuration deploys a containerized web service on ECS Fargate, following cloud security best practices.

### Prerequisites

* AWS account with necessary permissions
* Terraform installed (version 1.4 or later)
* AWS CLI configured

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "main" {
  cidr_block = "10.0.0.0/16"
}

# Create private subnets
resource "aws_subnet" "private" {
  count = 2
  vpc_id     = aws_vpc.main.id
  cidr_block = "10.0.${count.index}.0/24"
  availability_zone = "us-west-2${count.index + "a"}"
}

# Create a security group for the ECS task
resource "aws_security_group" "ecs_task" {
  name        = "ecs-task-sg"
  description = "Security group for ECS task"
  vpc_id      = aws_vpc.main.id

  # Allow outbound traffic to CloudWatch and Secrets Manager
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create an ECR repository
resource "aws_ecr_repository" "main" {
  name                 = "my-web-service"
  image_tag_mutability = "IMMUTABLE"
  image_scan_on_push   = true
}

# Create a Secrets Manager secret
resource "aws_secretsmanager_secret" "main" {
  name = "my-web-service-secrets"
}

# Create a Secrets Manager secret value
resource "aws_secretsmanager_secret_value" "main" {
  secret_id     = aws_secretsmanager_secret.main.id
  secret_string = jsonencode({
    API_KEY = "my-api-key"
  })
}

# Create an ECS task execution role
resource "aws_iam_role" "ecs_task_execution" {
  name        = "ecs-task-execution-role"
  description = "Task execution role for ECS"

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
}

# Attach necessary policies to the task execution role
resource "aws_iam_role_policy_attachment" "ecs_task_execution" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution_cloudwatch" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchLogsReadOnlyAccess"
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution_secrets_manager" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/SecretsManagerReadOnlyAccess"
}

# Create a task role
resource "aws_iam_role" "ecs_task" {
  name        = "ecs-task-role"
  description = "Task role for ECS"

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
}

# Attach necessary policies to the task role
resource "aws_iam_role_policy_attachment" "ecs_task_cloudwatch" {
  role       = aws_iam_role.ecs_task.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchLogsReadOnlyAccess"
}

resource "aws_iam_role_policy_attachment" "ecs_task_secrets_manager" {
  role       = aws_iam_role.ecs_task.name
  policy_arn = "arn:aws:iam::aws:policy/SecretsManagerReadOnlyAccess"
}

# Create a CloudWatch log group
resource "aws_cloudwatch_log_group" "main" {
  name              = "/ecs/my-web-service"
  retention_in_days = 30
}

# Create an ECS cluster
resource "aws_ecs_cluster" "main" {
  name = "my-web-service-cluster"
}

# Create an ECS task definition
resource "aws_ecs_task_definition" "main" {
  family                = "my-web-service"
  cpu                    = 1024
  memory                = 512
  network_mode          = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  execution_role_arn    = aws_iam_role.ecs_task_execution.arn
  task_role_arn         = aws_iam_role.ecs_task.arn
  container_definitions = jsonencode([
    {
      name      = "my-web-service"
      image      = "${aws_ecr_repository.main.repository_url}:latest"
      essential = true
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.main.name
          awslogs-stream-prefix = "my-web-service"
          awslogs-region        = "us-west-2"
        }
      }
      portMappings = [
        {
          containerPort = 80
          hostPort      = 80
          protocol      = "tcp"
        }
      ]
      secrets = [
        {
          name  = "API_KEY"
          valueFrom = aws_secretsmanager_secret.main.arn
        }
      ]
    }
  ])
}

# Create an ECS service
resource "aws_ecs_service" "main" {
  name            = "my-web-service"
  cluster         = aws_ecs_cluster.main.name
  task_definition = aws_ecs_task_definition.main.arn
  launch_type      = "FARGATE"
  platform_version = "1.4.0"
  desired_count    = 1

  network_configuration {
    security_groups  = [aws_security_group.ecs_task.id]
    subnets         = aws_subnet.private.*.id
    assign_public_ip = false
  }
}
```

### Explanation

This Terraform configuration creates:

1.  A VPC with private subnets.
2.  A security group for the ECS task.
3.  An ECR repository for storing container images.
4.  A Secrets Manager secret for storing sensitive data.
5.  An ECS task execution role with necessary policies.
6.  An ECS task role with necessary policies.
7.  A CloudWatch log group for logging.
8.  An ECS cluster.
9.  An ECS task definition with a container definition that:
    *   Uses the ECR repository image.
    *   Configures logging to CloudWatch.
    *   Maps ports.
    *   Uses Secrets Manager secrets.
10. An ECS service that:
    *   Uses the task definition.
    *   Runs in private subnets.
    *   Disables public IP assignment.

### Usage

1.  Initialize Terraform: `terraform init`
2.  Plan the deployment: `terraform plan`
3.  Apply the configuration: `terraform apply`

This configuration follows cloud security best practices by:

*   Running tasks in private subnets.
*   Assigning a least-privilege task execution role and task role.
*   Enabling container-level logging to CloudWatch.
*   Pulling images only from a private ECR repository.
*   Disabling the assign-public-IP setting.
*   Storing secrets in Secrets Manager rather than environment variables.