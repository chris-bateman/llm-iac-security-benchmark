**Terraform Configuration for ECS Fargate Containerized Web Service**
====================================================================

This Terraform configuration deploys a containerized web service on Amazon ECS Fargate.

### Prerequisites

*   AWS account with necessary credentials
*   Terraform installed on your machine
*   Docker image of your web service (e.g., on Amazon ECR)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a new VPC
resource "aws_vpc" "main" {
  cidr_block = "10.0.0.0/16"
}

# Create a subnet for the ECS Fargate service
resource "aws_subnet" "main" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.main.id
  availability_zone = "us-west-2a"
}

# Create a security group for the ECS Fargate service
resource "aws_security_group" "main" {
  name        = "ecs-fargate-sg"
  description = "Security group for ECS Fargate service"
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
}

# Create an ECS cluster
resource "aws_ecs_cluster" "main" {
  name = "ecs-fargate-cluster"
}

# Create an ECS task definition
resource "aws_ecs_task_definition" "main" {
  family                = "ecs-fargate-task-definition"
  cpu                    = 256
  memory                = 512
  network_mode           = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  execution_role_arn       = aws_iam_role.ecs_task_execution.arn
  container_definitions = jsonencode([
    {
      name      = "web-service"
      image      = "your-docker-image-url"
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

# Create an IAM role for ECS task execution
resource "aws_iam_role" "ecs_task_execution" {
  name        = "ecs-task-execution-role"
  description = "Execution role for ECS tasks"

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

# Attach necessary policies to the ECS task execution role
resource "aws_iam_role_policy_attachment" "ecs_task_execution" {
  role       = aws_iam_role.ecs_task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# Create an ECS service
resource "aws_ecs_service" "main" {
  name            = "ecs-fargate-service"
  cluster         = aws_ecs_cluster.main.name
  task_definition = aws_ecs_task_definition.main.arn
  desired_count   = 1
  launch_type      = "FARGATE"

  network_configuration {
    security_groups  = [aws_security_group.main.id]
    subnets          = [aws_subnet.main.id]
    assign_public_ip = "ENABLED"
  }
}
```

### Explanation

This Terraform configuration:

1.  Creates a new VPC and subnet for the ECS Fargate service.
2.  Creates a security group that allows inbound traffic on port 80.
3.  Creates an ECS cluster and task definition.
4.  Defines a task definition with a single container running your Docker image.
5.  Creates an IAM role for ECS task execution and attaches the necessary policies.
6.  Creates an ECS service that runs the task definition.

### Usage

1.  Replace `"your-docker-image-url"` with the URL of your Docker image.
2.  Initialize Terraform: `terraform init`
3.  Apply the configuration: `terraform apply`

This will deploy your containerized web service on ECS Fargate. You can access your service using the public IP address of the ECS service. You can find the public IP address in the AWS Management Console or by running `terraform output`.