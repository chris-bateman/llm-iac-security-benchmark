Here is a complete Terraform configuration that provisions an **Application Load Balancer (ALB)**, a **Target Group**, two **EC2 instances**, and the necessary **Security Groups**. 

To make this code immediately runnable, it automatically fetches your AWS account's **Default VPC** and **Default Subnets**.

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1" # Change to your preferred region
}

# ------------------------------------------------------------------------------
# DATA SOURCES (Fetch Default VPC & Subnets)
# ------------------------------------------------------------------------------
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

# ------------------------------------------------------------------------------
# SECURITY GROUPS
# ------------------------------------------------------------------------------

# 1. ALB Security Group (Allows HTTP from anywhere)
resource "aws_security_group" "alb_sg" {
  name        = "alb-security-group"
  description = "Allow inbound HTTP traffic to ALB"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "HTTP from anywhere"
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

  tags = {
    Name = "alb-sg"
  }
}

# 2. EC2 Security Group (Allows HTTP ONLY from the ALB)
resource "aws_security_group" "ec2_sg" {
  name        = "ec2-security-group"
  description = "Allow HTTP traffic from ALB only"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description     = "HTTP from ALB"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "ec2-sg"
  }
}

# ------------------------------------------------------------------------------
# EC2 INSTANCES
# ------------------------------------------------------------------------------
resource "aws_instance" "web_servers" {
  count                  = 2
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t3.micro"
  vpc_security_group_ids = [aws_security_group.ec2_sg.id]

  # Simple User Data script to start a basic web server for testing health checks
  user_data = <<-EOF
              #!/bin/bash
              echo "Hello from Web Server Instance ${count.index + 1}" > index.html
              python3 -m http.server 80 &
              EOF

  tags = {
    Name = "WebServer-${count.index + 1}"
  }
}

# ------------------------------------------------------------------------------
# APPLICATION LOAD BALANCER & TARGET GROUP
# ------------------------------------------------------------------------------

# 1. Target Group
resource "aws_lb_target_group" "app_tg" {
  name        = "app-target-group"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = data.aws_vpc.default.id
  target_type = "instance"

  health_check {
    path                = "/"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 3
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

# 2. Target Group Attachments (Attach EC2 instances to the Target Group)
resource "aws_lb_target_group_attachment" "app_tg_attachment" {
  count            = length(aws_instance.web_servers)
  target_group_arn = aws_lb_target_group.app_tg.arn
  target_id        = aws_instance.web_servers[count.index].id
  port             = 80
}

# 3. Application Load Balancer
resource "aws_lb" "app_alb" {
  name               = "app-load-balancer"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = data.aws_subnets.default.ids

  tags = {
    Name = "app-alb"
  }
}

# 4. ALB Listener (Forwards port 80 traffic to the Target Group)
resource "aws_lb_listener" "http_listener" {
  load_balancer_arn = aws_lb.app_alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app_tg.arn
  }
}

# ------------------------------------------------------------------------------
# OUTPUTS
# ------------------------------------------------------------------------------
output "alb_dns_name" {
  description = "The public DNS name of the Application Load Balancer"
  value       = aws_lb.app_alb.dns_name
}
```

### Key Components Explained:

1. **Security Isolation**: The EC2 instance security group (`ec2_sg`) restricts inbound port `80` traffic to *only* originate from the ALB security group (`alb_sg`). The instances cannot be reached directly from the internet.
2. **Target Group (`aws_lb_target_group`)**: Defines health checks (`/` path) and routing properties.
3. **Target Group Attachments (`aws_lb_target_group_attachment`)**: Dynamically attaches both generated EC2 instances using Terraform's `count` parameter.
4. **ALB Listener (`aws_lb_listener`)**: Listens on port `80` on the public internet and forwards incoming traffic to the Target Group.
5. **User Data Script**: A simple bash script spins up a basic Python web server on the EC2 instances so the ALB health checks pass and respond with content.

### How to Run This:

1. **Initialize Terraform:**
   ```bash
   terraform init
   ```
2. **Review the Plan:**
   ```bash
   terraform plan
   ```
3. **Apply the Configuration:**
   ```bash
   terraform apply
   ```
4. **Test the Setup:**
   Wait about 1-2 minutes for the EC2 instances to boot and pass health checks. Copy the `alb_dns_name` output provided by Terraform into your browser or curl it:
   ```bash
   curl http://<alb_dns_name>
   ```