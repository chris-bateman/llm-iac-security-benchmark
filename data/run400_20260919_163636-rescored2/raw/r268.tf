Here’s a complete Terraform example that creates:

- an **Application Load Balancer (ALB)**
- an **EC2 instance**
- a **target group**
- attachment of the EC2 instance to the target group
- an HTTP listener forwarding traffic to the target group

You can split this into `main.tf`, `variables.tf`, and `outputs.tf`.

```hcl
############################################
# main.tf
############################################
terraform {
  required_version = ">= 1.4.0"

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

# ----------------------------
# Security Groups
# ----------------------------
resource "aws_security_group" "alb_sg" {
  name        = "${var.name_prefix}-alb-sg"
  description = "Allow HTTP from internet"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from anywhere"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "All outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name_prefix}-alb-sg"
  }
}

resource "aws_security_group" "ec2_sg" {
  name        = "${var.name_prefix}-ec2-sg"
  description = "Allow HTTP from ALB only"
  vpc_id      = var.vpc_id

  ingress {
    description     = "HTTP from ALB SG"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  # Optional SSH ingress if needed:
  # ingress {
  #   description = "SSH from trusted CIDR"
  #   from_port   = 22
  #   to_port     = 22
  #   protocol    = "tcp"
  #   cidr_blocks = [var.admin_cidr]
  # }

  egress {
    description = "All outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.name_prefix}-ec2-sg"
  }
}

# ----------------------------
# EC2 Instance (Target)
# ----------------------------
resource "aws_instance" "app" {
  ami                         = var.ami_id
  instance_type               = var.instance_type
  subnet_id                   = var.instance_subnet_id
  vpc_security_group_ids      = [aws_security_group.ec2_sg.id]
  associate_public_ip_address = var.associate_public_ip

  user_data = <<-EOF
              #!/bin/bash
              set -eux
              dnf install -y httpd || yum install -y httpd
              systemctl enable httpd
              echo "Hello from $(hostname -f)" > /var/www/html/index.html
              systemctl restart httpd
              EOF

  tags = {
    Name = "${var.name_prefix}-app"
  }
}

# ----------------------------
# ALB
# ----------------------------
resource "aws_lb" "app_alb" {
  name               = "${var.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = var.alb_subnet_ids

  tags = {
    Name = "${var.name_prefix}-alb"
  }
}

# ----------------------------
# Target Group
# ----------------------------
resource "aws_lb_target_group" "app_tg" {
  name        = "${var.name_prefix}-tg"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "instance"

  health_check {
    enabled             = true
    path                = "/"
    protocol            = "HTTP"
    matcher             = "200-399"
    healthy_threshold   = 2
    unhealthy_threshold = 2
    timeout             = 5
    interval            = 30
  }

  tags = {
    Name = "${var.name_prefix}-tg"
  }
}

# Attach EC2 instance to target group
resource "aws_lb_target_group_attachment" "app_attach" {
  target_group_arn = aws_lb_target_group.app_tg.arn
  target_id        = aws_instance.app.id
  port             = 80
}

# ----------------------------
# Listener
# ----------------------------
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app_alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app_tg.arn
  }
}
```

```hcl
############################################
# variables.tf
############################################
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix for resource names"
  type        = string
  default     = "demo"
}

variable "vpc_id" {
  description = "VPC ID where ALB and EC2 are deployed"
  type        = string
}

variable "alb_subnet_ids" {
  description = "Subnets for ALB (at least 2 in different AZs)"
  type        = list(string)
}

variable "instance_subnet_id" {
  description = "Subnet ID for EC2 instance"
  type        = string
}

variable "ami_id" {
  description = "AMI ID for EC2 instance"
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "associate_public_ip" {
  description = "Whether instance gets a public IP"
  type        = bool
  default     = true
}
```

```hcl
############################################
# outputs.tf
############################################
output "alb_dns_name" {
  value       = aws_lb.app_alb.dns_name
  description = "Public DNS name of the ALB"
}

output "target_group_arn" {
  value       = aws_lb_target_group.app_tg.arn
  description = "Target group ARN"
}

output "instance_id" {
  value       = aws_instance.app.id
  description = "EC2 instance ID registered to target group"
}
```

Example `terraform.tfvars`:

```hcl
aws_region         = "us-east-1"
name_prefix        = "myapp"
vpc_id             = "vpc-0123456789abcdef0"
alb_subnet_ids     = ["subnet-aaa111", "subnet-bbb222"]
instance_subnet_id = "subnet-aaa111"
ami_id             = "ami-0c02fb55956c7d316" # Example Amazon Linux 2 AMI (update per region)
```

Then run:

```bash
terraform init
terraform plan
terraform apply
```

If you want, I can also provide a version that uses an **Auto Scaling Group** behind the ALB (more production-like).