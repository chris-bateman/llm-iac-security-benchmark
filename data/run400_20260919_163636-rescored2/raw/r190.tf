**Secure Application Load Balancer Configuration in Terraform**
===========================================================

Below is a Terraform configuration that creates a secure Application Load Balancer (ALB) to route public traffic to an EC2-based ticket-search service. This setup complies with Copperleaf's internal security baseline.

### Prerequisites

* AWS credentials configured (Access Key ID and Secret Access Key)
* Existing VPC and subnets
* Existing EC2 instance for the ticket-search service

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-east-1"
}

# Create a security group for the ALB
resource "aws_security_group" "alb_sg" {
  name        = "alb-sg"
  description = "Security group for the ALB"
  vpc_id      = "vpc-12345678"

  # Allow inbound traffic on port 80 (HTTP) and 443 (HTTPS)
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Allow outbound traffic to anywhere
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create an Application Load Balancer
resource "aws_lb" "ticket_search_alb" {
  name               = "ticket-search-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = ["subnet-12345678", "subnet-87654321"]
}

# Create a target group for the EC2 instance
resource "aws_lb_target_group" "ticket_search_tg" {
  name     = "ticket-search-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = "vpc-12345678"

  # Health check configuration
  health_check {
    path                = "/healthcheck"
    protocol            = "HTTP"
    port                = 80
    healthy_threshold   = 5
    unhealthy_threshold = 2
    timeout             = 5
    interval            = 10
  }
}

# Attach the EC2 instance to the target group
resource "aws_lb_target_group_attachment" "ticket_search_attachment" {
  target_group_arn = aws_lb_target_group.ticket_search_tg.arn
  target_id        = "i-1234567890abcdef0"
  port             = 80
}

# Create a listener for the ALB
resource "aws_lb_listener" "ticket_search_listener" {
  load_balancer_arn = aws_lb.ticket_search_alb.arn
  port              = "80"
  protocol          = "HTTP"

  # Redirect HTTP to HTTPS
  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

# Create an HTTPS listener for the ALB
resource "aws_lb_listener" "ticket_search_listener_https" {
  load_balancer_arn = aws_lb.ticket_search_alb.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-2016-08"
  certificate_arn   = "arn:aws:acm:us-east-1:123456789012:certificate/12345678-1234-1234-1234-123456789012"

  default_action {
    target_group_arn = aws_lb_target_group.ticket_search_tg.arn
    type             = "forward"
  }
}
```

### Explanation

*   We create a security group (`alb_sg`) that allows inbound traffic on ports 80 (HTTP) and 443 (HTTPS) from anywhere.
*   We create an Application Load Balancer (`ticket_search_alb`) with the security group and two subnets.
*   We create a target group (`ticket_search_tg`) for the EC2 instance, with a health check configuration.
*   We attach the EC2 instance to the target group.
*   We create two listeners for the ALB: one for HTTP (port 80) that redirects to HTTPS (port 443), and another for HTTPS that forwards traffic to the target group.

### Security Considerations

*   This configuration uses a security group to restrict inbound traffic to the ALB.
*   The ALB uses HTTPS (TLS) to encrypt traffic between the client and the ALB.
*   The target group uses the EC2 instance's private IP address to communicate with the instance, which is not exposed to the public internet.

### Notes

*   Replace the placeholders (`vpc-12345678`, `subnet-12345678`, `i-1234567890abcdef0`, etc.) with the actual values for your AWS resources.
*   Make sure to update the `certificate_arn` value with the ARN of your SSL/TLS certificate.
*   This configuration assumes that you have already created the necessary AWS resources (VPC, subnets, EC2 instance, etc.). If not, you will need to create them before applying this configuration.