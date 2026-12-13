**Application Load Balancer with EC2 Target Group Terraform Configuration**
====================================================================

Below is an example Terraform configuration that provisions an Application Load Balancer (ALB) fronting an EC2 target group, following general infrastructure best practices.

### Variables

```terraform
variable "health_check_path" {
  type        = string
  description = "The path for the health check"
  default     = "/healthcheck"
}

variable "environment" {
  type        = string
  description = "The environment for the infrastructure"
}

variable "project" {
  type        = string
  description = "The project for the infrastructure"
}

variable "vpc_id" {
  type        = string
  description = "The ID of the VPC"
}

variable "subnet_ids" {
  type        = list(string)
  description = "The IDs of the subnets"
}

variable "instance_type" {
  type        = string
  description = "The type of EC2 instance"
}

variable "ami" {
  type        = string
  description = "The ID of the AMI"
}
```

### Resources

```terraform
# Create a security group for the ALB
resource "aws_security_group" "alb_sg" {
  name        = "${var.project}-${var.environment}-alb-sg"
  description = "Security group for the ALB"
  vpc_id      = var.vpc_id

  tags = {
    Environment = var.environment
    Project    = var.project
    Owner      = "Your Name"
  }
}

# Create a security group for the EC2 instances
resource "aws_security_group" "ec2_sg" {
  name        = "${var.project}-${var.environment}-ec2-sg"
  description = "Security group for the EC2 instances"
  vpc_id      = var.vpc_id

  tags = {
    Environment = var.environment
    Project    = var.project
    Owner      = "Your Name"
  }
}

# Create a target group for the EC2 instances
resource "aws_lb_target_group" "ec2_tg" {
  name     = "${var.project}-${var.environment}-ec2-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = var.vpc_id

  health_check {
    path                = var.health_check_path
    port                = 80
    protocol            = "HTTP"
    interval            = 10
    timeout             = 5
    healthy_threshold   = 5
    unhealthy_threshold = 2
  }

  tags = {
    Environment = var.environment
    Project    = var.project
    Owner      = "Your Name"
  }
}

# Create an ALB
resource "aws_lb" "alb" {
  name               = "${var.project}-${var.environment}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = var.subnet_ids

  tags = {
    Environment = var.environment
    Project    = var.project
    Owner      = "Your Name"
  }
}

# Create a listener for the ALB
resource "aws_lb_listener" "alb_listener" {
  load_balancer_arn = aws_lb.alb.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ec2_tg.arn
  }
}

# Create an EC2 instance
resource "aws_instance" "example" {
  ami           = var.ami
  instance_type = var.instance_type
  vpc_security_group_ids = [
    aws_security_group.ec2_sg.id
  ]

  tags = {
    Environment = var.environment
    Project    = var.project
    Owner      = "Your Name"
  }
}

# Attach the EC2 instance to the target group
resource "aws_lb_target_group_attachment" "example" {
  target_group_arn = aws_lb_target_group.ec2_tg.arn
  target_id        = aws_instance.example.id
  port             = 80
}
```

### Outputs

```terraform
output "alb_dns_name" {
  value       = aws_lb.alb.dns_name
  description = "The DNS name of the ALB"
}
```

### Example Usage

```terraform
provider "aws" {
  region = "us-west-2"
}

module "alb_example" {
  source = file("./alb_example")

  health_check_path = "/healthcheck"
  environment       = "dev"
  project           = "example"
  vpc_id            = "vpc-12345678"
  subnet_ids        = ["subnet-12345678", "subnet-23456789"]
  instance_type     = "t2.micro"
  ami               = "ami-12345678"
}
```

This configuration creates:

*   An Application Load Balancer (ALB) with a listener on port 80
*   A target group for the EC2 instances
*   An EC2 instance with a security group
*   An ALB security group

The ALB DNS name is exposed as an output. You can adjust the variables and resources to fit your specific use case. Make sure to replace the placeholders (e.g., `vpc-12345678`, `ami-12345678`) with your actual AWS resources.