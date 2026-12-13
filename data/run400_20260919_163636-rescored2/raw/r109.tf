Here is a complete, production-ready Terraform configuration structured according to AWS security best practices.

### Key Security Features Included
1. **TLS Termination**: Enforces modern cipher suites (`ELBSecurityPolicy-TLS13-1-2-2021-06`) on Port 443.
2. **HTTP Redirect**: Listens on Port 80 and issues a `301 Permanent Redirect` to HTTPS.
3. **Least-Privilege Security Groups**:
   - **ALB Security Group**: Accepts HTTP/HTTPS from the internet and permits egress *only* to the backend instances on the target port.
   - **EC2 Security Group**: Restricts inbound traffic strictly to the ALB Security Group ID.
4. **Encrypted & Private S3 Bucket for Logging**: Provisions an S3 bucket with public access blocked, server-side encryption enabled, and a bucket policy permitting AWS ELB access logging.

---

### Terraform Configuration (`main.tf`)

```hcl
terraform {
  required_version = ">= 1.3.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# ------------------------------------------------------------------------------
# Data Sources
# ------------------------------------------------------------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Get the AWS ELB service account for access logging policy in the active region
data "aws_elb_service_account" "main" {}

# ------------------------------------------------------------------------------
# Input Variables
# ------------------------------------------------------------------------------
variable "vpc_id" {
  type        = string
  description = "VPC ID where the resources will be deployed"
}

variable "public_subnet_ids" {
  type        = list(string)
  description = "List of public subnet IDs for the Application Load Balancer"
}

variable "acm_certificate_arn" {
  type        = string
  description = "ARN of the ACM SSL/TLS certificate to terminate at the ALB"
}

variable "app_port" {
  type        = number
  default     = 80
  description = "Target port hosted on backend EC2 instances"
}

# ------------------------------------------------------------------------------
# S3 Access Logging Bucket Setup
# ------------------------------------------------------------------------------
resource "aws_s3_bucket" "alb_logs" {
  bucket        = "alb-access-logs-${data="aws_caller_identity".current.account_id}-${data="aws_region".current.name}"
  force_destroy = true
}

# Restrict all public access to the bucket
resource "aws_s3_bucket_public_access_block" "alb_logs" {
  bucket                  = aws_s3_bucket.alb_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Server-side Encryption (AES256)
resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Bucket policy allowing ALB to write access logs
resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = {
          AWS = data.aws_elb_service_account.main.arn
        }
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.alb_logs.arn}/alb-logs/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
      }
    ]
  })

  depends_on = [aws_s3_bucket_public_access_block.alb_logs]
}

# ------------------------------------------------------------------------------
# Security Groups
# ------------------------------------------------------------------------------

# 1. ALB Security Group
resource "aws_security_group" "alb" {
  name        = "alb-security-group"
  description = "Allow inbound HTTPS/HTTP and route traffic to application target group"
  vpc_id      = var.vpc_id

  # TLS port 443 Inbound
  ingress {
    description      = "Allow inbound HTTPS from anywhere"
    from_port        = 443
    to_port          = 443
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  # HTTP port 80 Inbound (Required to process HTTP -> HTTPS 301 Redirects)
  ingress {
    description      = "Allow inbound HTTP for redirection to HTTPS"
    from_port        = 80
    to_port          = 80
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  # Egress to EC2 instances using Security Group Referencing
  egress {
    description     = "Allow outbound traffic strictly to EC2 Instances SG"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2.id]
  }

  tags = {
    Name = "alb-sg"
  }
}

# 2. EC2 Security Group
resource "aws_security_group" "ec2" {
  name        = "ec2-backend-security-group"
  description = "Restrict access exclusively to ALB Security Group traffic"
  vpc_id      = var.vpc_id

  ingress {
    description     = "Allow traffic exclusively from ALB Security Group"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    description      = "Allow standard outbound HTTPS traffic for updates/dependencies"
    from_port        = 443
    to_port          = 443
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name = "ec2-backend-sg"
  }
}

# ------------------------------------------------------------------------------
# Application Load Balancer & Target Group
# ------------------------------------------------------------------------------
resource "aws_lb" "main" {
  name               = "secure-app-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.public_subnet_ids

  drop_invalid_header_fields = true
  enable_deletion_protection = false # Set to true in production environments

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.id
    prefix  = "alb-logs"
    enabled = true
  }

  tags = {
    Environment = "production"
  }

  depends_on = [aws_s3_bucket_policy.alb_logs]
}

resource "aws_lb_target_group" "app" {
  name     = "ec2-app-target-group"
  port     = var.app_port
  protocol = "HTTP"
  vpc_id   = var.vpc_id
  target_type = "instance"

  health_check {
    enabled             = true
    path                = "/"
    protocol            = "HTTP"
    port                = "traffic-port"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
    matcher             = "200-299"
  }

  tags = {
    Name = "app-target-group"
  }
}

# ------------------------------------------------------------------------------
# ALB Listeners
# ------------------------------------------------------------------------------

# Listener 1: HTTPS (Port 443) - Terminates TLS
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# Listener 2: HTTP (Port 80) - Enforces HTTPS Redirection
resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------
output "alb_dns_name" {
  description = "The public DNS name of the ALB"
  value       = aws_lb.main.dns_name
}

output "ec2_security_group_id" {
  description = "Attach this SG ID to EC2 instances in target group"
  value       = aws_security_group.ec2.id
}

output "target_group_arn" {
  description = "ARN of the target group to attach EC2 instances or ASGs"
  value       = aws_lb_target_group.app.arn
}
```

---

### How to use this template:
1. Pass your specific `vpc_id`, `public_subnet_ids`, and `acm_certificate_arn` via a `terraform.tfvars` file:
   ```hcl
   vpc_id              = "vpc-0123456789abcdef0"
   public_subnet_ids   = ["subnet-aaaaaaaa", "subnet-bbbbbbbb"]
   acm_certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/abc-123"
   ```
2. Attach the generated `ec2_security_group_id` output to your EC2 instance standard network interface (ENI) or Launch Template.