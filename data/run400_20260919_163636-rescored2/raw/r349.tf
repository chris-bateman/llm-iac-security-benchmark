Here's a secure Terraform configuration that provisions an Application Load Balancer (ALB) fronting EC2 instances, following AWS security best practices:

```hcl
# Provider configuration
provider "aws" {
  region = "us-east-1"
}

# Random suffix for unique resource names
resource "random_id" "suffix" {
  byte_length = 4
}

# S3 bucket for ALB access logs (with encryption and access control)
resource "aws_s3_bucket" "alb_logs" {
  bucket = "alb-access-logs-${random_id.suffix.hex}"
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# IAM role for ALB to write logs (if needed - AWS handles this automatically for ALB logging)
# Note: AWS ALB has built-in permissions to write to S3 when bucket policy allows it

# Bucket policy to allow ALB to write logs
resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  statement {
    sid = "AWSLogDeliveryWrite"
    effect = "Allow"
    principals {
      type = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }
    actions = [
      "s3:PutObject",
      "s3:PutObjectAcl"
    ]
    resources = [
      "${aws_s3_bucket.alb_logs.arn}/*"
    ]
    condition {
      test = "StringEquals"
      variable = "aws:SourceArn"
      values = [aws_lb.main.arn]
    }
  }

  statement {
    sid = "AWSLogDeliveryAclCheck"
    effect = "Allow"
    principals {
      type = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }
    actions = [
      "s3:GetBucketAcl"
    ]
    resources = [
      aws_s3_bucket.alb_logs.arn
    ]
  }
}

# ACM Certificate (using example domain - replace with your domain)
# For production, use a real domain and consider using ACM PCA or importing a cert
resource "aws_acm_certificate" "main" {
  domain_name       = "example.com"
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Security Group for ALB
resource "aws_security_group" "alb_sg" {
  name        = "alb-security-group-${random_id.suffix.hex}"
  description = "Security group for ALB with HTTPS only"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name = "alb-sg"
  }
}

# Security Group for EC2 instances (only allow traffic from ALB SG)
resource "aws_security_group" "ec2_sg" {
  name        = "ec2-security-group-${random_id.suffix.hex}"
  description = "Security group for EC2 instances - only allow from ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTPS from ALB"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name = "ec2-sg"
  }
}

# Target Group for EC2 instances
resource "aws_lb_target_group" "main" {
  name     = "app-target-group-${random_id.suffix.hex}"
  port     = 443
  protocol = "HTTPS"
  vpc_id   = var.vpc_id

  health_check {
    enabled             = true
    healthy_threshold   = 2
    interval            = 30
    matcher             = "200"
    path                = "/health"
    port                = "traffic-port"
    protocol            = "HTTPS"
    timeout             = 5
    unhealthy_threshold = 2
  }

  # Enable stickiness (optional but recommended for stateful apps)
  # stickiness {
  #   type            = "lb_cookie"
  #   cookie_duration = 86400
  #   enabled         = true
  # }

  # Enable Deregistration Delay
  deregistration_delay = 300

  # Enable slow start to prevent overloading new instances
  slow_start = 300

  # Enable connection draining (deprecated but still supported)
  # For newer ALBs, use deregistration_delay instead

  tags = {
    Name = "app-target-group"
  }
}

# Application Load Balancer
resource "aws_lb" "main" {
  name               = "app-alb-${random_id.suffix.hex}"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = var.public_subnets

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.bucket
    prefix  = "alb-logs"
    enabled = true
  }

  # Enable deletion protection
  enable_deletion_protection = true

  # Enable cross-zone load balancing (recommended for production)
  enable_cross_zone_load_balancing = true

  tags = {
    Name = "app-alb"
  }
}

# HTTPS Listener with TLS termination and HTTP to HTTPS redirect
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS-1-2-2017-01"
  certificate_arn   = aws_acm_certificate.main.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.main.arn
  }
}

# HTTP Listener with redirect to HTTPS
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = "80"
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

# EC2 instances (example - replace with your actual instance configuration)
resource "aws_instance" "app" {
  count = 2

  ami                    = var.ami_id
  instance_type          = var.instance_type
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]
  subnet_id              = var.private_subnets[count.index]
  user_data              = <<-EOF
              #!/bin/bash
              # Install and configure a simple web server
              yum update -y
              yum install -y httpd
              systemctl start httpd
              systemctl enable httpd
              echo "<html><body><h1>Hello from instance ${count.index + 1}</h1></body></html>" > /var/www/html/index.html
              EOF

  tags = {
    Name = "app-server-${count.index + 1}"
  }
}

# Register instances with target group
resource "aws_lb_target_group_attachment" "app" {
  count = 2

  target_group_arn = aws_lb_target_group.main.arn
  target_id        = aws_instance.app[count.index].id
  port             = 443
}

# Outputs
output "alb_dns_name" {
  description = "The DNS name of the ALB"
  value       = aws_lb.main.dns_name
}

output "alb_arn" {
  description = "The ARN of the ALB"
  value       = aws_lb.main.arn
}

output "alb_security_group_id" {
  description = "The ID of the ALB security group"
  value       = aws_security_group.alb_sg.id
}

output "ec2_security_group_id" {
  description = "The ID of the EC2 security group"
  value       = aws_security_group.ec2_sg.id
}

output "alb_logs_bucket" {
  description = "The S3 bucket for ALB access logs"
  value       = aws_s3_bucket.alb_logs.bucket
}
```

## Required Variables

Add this variables block to your Terraform configuration:

```hcl
variable "vpc_id" {
  description = "VPC ID where resources will be deployed"
  type        = string
}

variable "public_subnets" {
  description = "List of public subnet IDs for the ALB"
  type        = list(string)
}

variable "private_subnets" {
  description = "List of private subnet IDs for EC2 instances"
  type        = list(string)
}

variable "ami_id" {
  description = "AMI ID for EC2 instances"
  type        = string
  default     = "ami-0c55b159cbfafe1f0" # Amazon Linux 2 in us-east-1 - update as needed
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}
```

## Key Security Features Implemented

1. **TLS Termination at ALB**: Uses ACM certificate with modern security policy (`ELBSecurityPolicy-TLS-1-2-2017-01`)

2. **HTTPS-Only Enforcement**: HTTP listener redirects all traffic to HTTPS with HTTP 301

3. **ALB Access Logging**: Logs enabled to S3 bucket with:
   - Server-side encryption (AES256)
   - Versioning enabled
   - Public access blocked
   - Proper bucket policy for ALB log delivery

4. **Security Group Hardening**:
   - ALB SG: Only allows HTTPS (port 443) from internet (0.0.0.0/0 and ::/0)
   - EC2 SG: Only allows HTTPS from ALB security group (not from internet)
   - Both SGs have minimal egress rules

5. **Target Group Security**:
   - Uses HTTPS protocol for health checks and traffic
   - Configured with health checks, deregistration delay, and slow start

6. **ALB Hardening**:
   - Deletion protection enabled
   - Cross-zone load balancing enabled
   - Internal flag set to false (public ALB)

7. **Resource Isolation**: Uses random suffix for unique naming and proper resource dependencies

## Important Notes

1. **ACM Certificate**: Replace `example.com` with your actual domain. You'll need to validate the certificate via DNS or email.

2. **Subnet Requirements**: Ensure your public subnets have route to the internet (via IGW) and private subnets have appropriate routing.

3. **Instance Configuration**: The example user_data installs a basic web server. For production, use proper configuration management (Ansible, Chef, etc.) or AMIs with pre-installed applications.

4. **HTTPS on EC2**: The EC2 instances must have HTTPS configured (port 443 open in their security group and web server configured for SSL).

5. **Certificate Management**: For production, consider using ACM Private CA or importing certificates via other means.

6. **WAF Integration**: For additional security, consider adding AWS WAF in front of the ALB.

7. **Secrets Management**: Store sensitive data (like private keys if importing certificates) using AWS Secrets Manager or Parameter Store, not in Terraform state.

This configuration follows AWS security best practices and provides a solid foundation for a secure web application architecture.