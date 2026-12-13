Here is a complete, production-ready Terraform configuration that provisions an AWS Application Load Balancer (ALB) routing traffic to an EC2 target group.

### Project Structure

You can place this in a single `main.tf` file or split it across standard Terraform files (`variables.tf`, `main.tf`, `outputs.tf`).

```hcl
# ------------------------------------------------------------------------------
# Terraform & Provider Configuration
# ------------------------------------------------------------------------------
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

# ------------------------------------------------------------------------------
# Input Variables
# ------------------------------------------------------------------------------
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region for infrastructure deployment"
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Deployment environment (e.g., dev, staging, prod)"
}

variable "project" {
  type        = string
  default     = "web-app"
  description = "Project name used for naming resources"
}

variable "owner" {
  type        = string
  default     = "engineering-team"
  description = "Owner/Team responsible for cost allocation and management"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the ALB and Target Group will be deployed"
}

variable "public_subnet_ids" {
  type        = list(string)
  description = "List of public subnet IDs across multiple AZs for the ALB"
}

variable "health_check_path" {
  type        = string
  default     = "/healthz"
  description = "HTTP path for the target group health check endpoint"
}

# ------------------------------------------------------------------------------
# Local Values (Consistent Naming & Tagging Best Practices)
# ------------------------------------------------------------------------------
locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = {
    Environment = var.environment
    Project     = var.project
    Owner       = var.owner
    ManagedBy   = "Terraform"
  }
}

# ------------------------------------------------------------------------------
# Security Group
# ------------------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name_prefix = "${local.name_prefix}-alb-sg-"
  description = "Allow HTTP ingress traffic to ALB"
  vpc_id      = var.vpc_id

  ingress {
    description      = "Allow incoming HTTP traffic"
    from_port        = 80
    to_port          = 80
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  egress {
    description      = "Allow all outbound traffic"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.name_prefix}-alb-sg"
    }
  )

  lifecycle {
    create_before_destroy = true
  }
}

# ------------------------------------------------------------------------------
# Target Group (EC2 Instances)
# ------------------------------------------------------------------------------
resource "aws_lb_target_group" "app" {
  name        = "${local.name_prefix}-tg"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "instance" # Targets EC2 Instance IDs

  health_check {
    enabled             = true
    path                = var.health_check_path
    protocol            = "HTTP"
    port                = "traffic-port"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 3
    matcher             = "200"
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.name_prefix}-tg"
    }
  )
}

# ------------------------------------------------------------------------------
# Application Load Balancer & Listener
# ------------------------------------------------------------------------------
resource "aws_lb" "main" {
  name               = "${local.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.public_subnet_ids

  enable_deletion_protection = false # Set to true for production systems

  tags = merge(
    local.common_tags,
    {
      Name = "${local.name_prefix}-alb"
    }
  )
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }

  tags = local.common_tags
}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------
output "alb_dns_name" {
  description = "The public DNS name of the Application Load Balancer"
  value       = aws_lb.main.dns_name
}

output "alb_arn" {
  description = "The ARN of the Application Load Balancer"
  value       = aws_lb.main.arn
}

output "target_group_arn" {
  description = "The ARN of the Target Group to attach EC2 instances to"
  value       = aws_lb_target_group.app.arn
}
```

---

### Key Best Practices Applied

1. **Consistent Naming Scheme**: Uses `local.name_prefix` (`${var.project}-${var.environment}`) across all resource names and tags (`Name` tag).
2. **Centralized Tagging**: Defines `local.common_tags` for metadata (`Owner`, `Project`, `Environment`, `ManagedBy`) to streamline AWS cost allocation tracking.
3. **Parameterization**:
   - `health_check_path` is configurable (defaults to `/healthz`).
   - `vpc_id` and `public_subnet_ids` are parameterized for environment reusability.
4. **Output Exposure**: Outputs the ALB's `dns_name` and key ARNs for downstream usage (e.g., DNS record configuration or attaching EC2 instances via `aws_lb_target_group_attachment` / Auto Scaling Groups).
5. **Zero-Downtime SG Updates**: Uses `lifecycle { create_before_destroy = true }` on security groups to prevent dependency lockups during updates.