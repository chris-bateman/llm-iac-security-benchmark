**ECS Fargate Containerised Web Service Terraform Configuration**
===========================================================

Below is a Terraform configuration that deploys a containerised web service on ECS Fargate, following general infrastructure best practices.

### Prerequisites

* Terraform 1.2 or later
* AWS Provider 4.0 or later
* Existing VPC and subnets

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Define input variables
variable "task_cpu" {
  type        = number
  default     = 256
  description = "The CPU to use for the task"
}

variable "task_memory" {
  type        = number
  default     = 512
  description = "The memory to use for the task in megabytes"
}

variable "service_name" {
  type        = string
  default     = "example-web-service"
  description = "The name of the service"
}

variable "container_image" {
  type        = string
  default     = "nginx:latest"
  description = "The Docker image to use for the container"
}

variable "container_port" {
  type        = number
  default     = 80
  description = "The port to expose for the container"
}

# Create ECS cluster
resource "aws_ecs_cluster" "this" {
  name = "${var.service_name}-cluster"
  tags = {
    Service = var.service_name
    Owner   = "Your Name"
  }
}

# Create ECS task definition
resource "aws_ecs_task_definition" "this" {
  family                = "${var.service_name}-task"
  cpu                    = var.task_cpu
  memory                = var.task_memory
  network_mode           = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  execution_role_arn    = aws_iam_role.this.arn
  container_definitions = jsonencode([
    {
      name      = "${var.service_name}-container"
      image      = var.container_image
      portMappings = [
        {
          containerPort = var.container_port
          hostPort      = var.container_port
          protocol      = "tcp"
        }
      ]
    }
  ])
  tags = {
    Service = var.service_name
    Owner   = "Your Name"
  }
}

# Create IAM role for ECS task
resource "aws_iam_role" "this" {
  name        = "${var.service_name}-ecs-task-role"
  description = "Execution role for ${var.service_name} ECS task"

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

resource "aws_iam_policy" "this" {
  name        = "${var.service_name}-ecs-task-policy"
  description = "Policy for ${var.service_name} ECS task"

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

resource "aws_iam_role_policy_attachment" "this" {
  role       = aws_iam_role.this.name
  policy_arn = aws_iam_policy.this.arn
}

# Create ECS service
resource "aws_ecs_service" "this" {
  name            = var.service_name
  cluster         = aws_ecs_cluster.this.name
  task_definition = aws_ecs_task_definition.this.arn
  launch_type      = "FARGATE"
  platform_version = "1.4.0"
  desired_count    = 1

  network_configuration {
    security_groups  = [aws_security_group.this.id]
    subnets          = ["subnet-12345678", "subnet-87654321"]
    assign_public_ip = "ENABLED"
  }

  tags = {
    Service = var.service_name
    Owner   = "Your Name"
  }
}

# Create security group for ECS service
resource "aws_security_group" "this" {
  name        = "${var.service_name}-sg"
  description = "Security group for ${var.service_name} ECS service"

  vpc_id = "vpc-12345678"

  ingress {
    from_port   = var.container_port
    to_port     = var.container_port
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
    Service = var.service_name
    Owner   = "Your Name"
  }
}

# Output the service name
output "service_name" {
  value       = var.service_name
  description = "The name of the service"
}
```

### Usage

To use this configuration, save it to a file named `main.tf` and run the following commands:

```bash
terraform init
terraform apply
```

This will create the necessary resources in your AWS account. You can modify the input variables at the top of the file to customize the configuration.

### Notes

* This configuration assumes that you have an existing VPC and subnets.
* You should replace the `subnet-12345678` and `vpc-12345678` placeholders with the actual IDs of your subnets and VPC.
* You should also update the `container_image` and `container_port` variables to match your specific use case.
* This configuration uses the `latest` tag for the Docker image, which may not be suitable for production environments. Consider using a specific version or digest instead.