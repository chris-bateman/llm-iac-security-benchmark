**Secure ALB and EC2 Configuration with Terraform**
=====================================================

Below is a Terraform configuration that provisions a secure Application Load Balancer (ALB) fronting an EC2 target group. This configuration applies cloud security best practices.

### Prerequisites

*   Terraform installed on your machine
*   An AWS account with the necessary credentials
*   A domain name and an ACM certificate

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

# Create a subnet for the ALB
resource "aws_subnet" "alb_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.main.id
  availability_zone = "us-west-2a"
}

# Create a subnet for the EC2 instances
resource "aws_subnet" "ec2_subnet" {
  cidr_block = "10.0.2.0/24"
  vpc_id     = aws_vpc.main.id
  availability_zone = "us-west-2a"
}

# Create an S3 bucket for ALB access logging
resource "aws_s3_bucket" "alb_logging" {
  bucket = "alb-logging-bucket-1234567890"
}

# Create an ACM certificate
resource "aws_acm_certificate" "example" {
  domain_name       = "example.com"
  validation_method = "DNS"
}

# Create an ALB security group
resource "aws_security_group" "alb_sg" {
  name        = "alb_sg"
  description = "Allow inbound traffic on port 443"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 443
    to_port     = 443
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

# Create an ALB
resource "aws_lb" "example" {
  name               = "example-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = [aws_subnet.alb_subnet.id]

  # Enable access logging
  access_logs {
    bucket  = aws_s3_bucket.alb_logging.id
    enabled = true
    prefix  = "alb-logs"
  }
}

# Create an ALB listener for HTTPS
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.example.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-2016-08"
  certificate_arn   = aws_acm_certificate.example.arn

  default_action {
    target_group_arn = aws_lb_target_group.example.arn
    type             = "forward"
  }
}

# Create an ALB listener for HTTP (redirect to HTTPS)
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.example.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    target_group_arn = aws_lb_target_group.example.arn
    type             = "redirect"
    redirect {
      http_redirect_code = "301"
      https_protocol    = "HTTPS"
      port              = "443"
      protocol          = "HTTPS"
      status_code       = "HTTP_301"
    }
  }
}

# Create a security group for EC2 instances
resource "aws_security_group" "ec2_sg" {
  name        = "ec2_sg"
  description = "Allow inbound traffic from ALB"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 0
    to_port         = 0
    protocol        = "-1"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create a target group for EC2 instances
resource "aws_lb_target_group" "example" {
  name     = "example-target-group"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id
}

# Create an EC2 instance
resource "aws_instance" "example" {
  ami           = "ami-0c94855ba95c71c99"
  instance_type = "t2.micro"
  subnet_id     = aws_subnet.ec2_subnet.id
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]
}

# Attach the EC2 instance to the target group
resource "aws_lb_target_group_attachment" "example" {
  target_group_arn = aws_lb_target_group.example.arn
  target_id        = aws_instance.example.id
  port             = 80
}
```

### Explanation

*   The configuration creates a VPC, subnets for the ALB and EC2 instances, an S3 bucket for ALB access logging, and an ACM certificate.
*   It creates an ALB security group that allows inbound traffic on port 443 and an EC2 security group that allows inbound traffic from the ALB security group.
*   The ALB is created with an HTTPS listener that terminates TLS with the ACM certificate and redirects HTTP traffic to HTTPS.
*   The ALB access logging is enabled and stored in the S3 bucket.
*   An EC2 instance is created and attached to the target group, which is associated with the ALB.

### Security Best Practices

*   **Terminate TLS at the ALB**: The ALB terminates TLS with the ACM certificate, which offloads the encryption and decryption from the EC2 instances.
*   **Enforce HTTPS-only**: The ALB listener for HTTP redirects traffic to HTTPS, ensuring that all traffic is encrypted.
*   **Enable ALB access logging**: The ALB access logging is enabled and stored in an S3 bucket, which provides visibility into the traffic and helps with security auditing and compliance.
*   **Restrict EC2 instances to receive traffic only from the ALB security group**: The EC2 security group only allows inbound traffic from the ALB security group, which reduces the attack surface and prevents unauthorized access to the EC2 instances.