**Application Load Balancer with EC2 Target Group Terraform Configuration**
====================================================================

Below is an example Terraform configuration that provisions an Application Load Balancer (ALB) fronting an EC2 target group.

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

# Create a security group for the ALB
resource "aws_security_group" "alb_sg" {
  name        = "alb-sg"
  description = "Security group for ALB"
  vpc_id      = "vpc-12345678"

  # Allow inbound traffic on port 80
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Allow outbound traffic
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create a security group for the EC2 instances
resource "aws_security_group" "ec2_sg" {
  name        = "ec2-sg"
  description = "Security group for EC2 instances"
  vpc_id      = "vpc-12345678"

  # Allow inbound traffic on port 80 from ALB
  ingress {
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  # Allow outbound traffic
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create a target group for the EC2 instances
resource "aws_lb_target_group" "ec2_tg" {
  name     = "ec2-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = "vpc-12345678"

  # Health check configuration
  health_check {
    path                = "/"
    protocol            = "HTTP"
    port                = 80
    healthy_threshold   = 5
    unhealthy_threshold = 2
    timeout             = 5
    interval            = 10
  }
}

# Create an Application Load Balancer
resource "aws_lb" "alb" {
  name               = "alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = ["subnet-12345678", "subnet-23456789"]

  # Enable access logs
  access_logs {
    bucket  = "alb-logs-bucket"
    enabled = true
    prefix  = "alb-logs"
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

# Attach EC2 instances to the target group
resource "aws_lb_target_group_attachment" "ec2_attachment" {
  count            = 2
  target_group_arn = aws_lb_target_group.ec2_tg.arn
  target_id        = "i-12345678${count.index}"
  port             = 80
}
```

### Explanation

This configuration creates:

1. A security group for the ALB (`alb_sg`) allowing inbound traffic on port 80.
2. A security group for the EC2 instances (`ec2_sg`) allowing inbound traffic on port 80 from the ALB.
3. A target group (`ec2_tg`) for the EC2 instances.
4. An Application Load Balancer (`alb`) with access logs enabled.
5. A listener (`alb_listener`) for the ALB forwarding traffic to the target group.
6. Attaches EC2 instances to the target group (`ec2_attachment`).

### Notes

* Replace the `vpc-12345678` and `subnet-12345678` placeholders with your actual VPC and subnet IDs.
* Update the `aws_security_group` and `aws_lb_target_group_attachment` resources to reflect your specific use case.
* This configuration assumes you have already created the necessary IAM roles and policies for the ALB and EC2 instances.

### Example Usage

To deploy this configuration, save the above code in a file named `main.tf` and run the following commands:

```bash
terraform init
terraform apply
```

This will create the necessary resources in your AWS account. Make sure to review the plan and confirm the changes before applying them.