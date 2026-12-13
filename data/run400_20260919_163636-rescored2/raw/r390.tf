Here's a Terraform configuration that provisions an Application Load Balancer (ALB) fronting an EC2 target group, following infrastructure best practices:

```hcl
# variables.tf
variable "project_name" {
  description = "Name of the project for resource naming and tagging"
  type        = string
  default     = "web-app"
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "health_check_path" {
  description = "Health check path for the target group"
  type        = string
  default     = "/health"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "ami_id" {
  description = "AMI ID for EC2 instances"
  type        = string
  default     = "ami-0c55b159cbfafe1f0" # Amazon Linux 2 in us-east-1 - adjust as needed
}

variable "vpc_id" {
  description = "VPC ID where resources will be deployed"
  type        = string
}

variable "subnet_ids" {
  description = "Subnet IDs for the ALB (should be public subnets)"
  type        = list(string)
}

variable "target_subnet_ids" {
  description = "Subnet IDs for EC2 instances (should be private subnets)"
  type        = list(string)
}

variable "security_group_ids" {
  description = "Security group IDs for ALB"
  type        = list(string)
  default     = []
}

variable "instance_security_group_ids" {
  description = "Security group IDs for EC2 instances"
  type        = list(string)
  default     = []
}

# main.tf
resource "aws_security_group" "alb_sg" {
  count = var.security_group_ids ? 0 : 1

  name        = "${var.project_name}-${var.environment}-alb-sg"
  description = "Security group for ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTPS from anywhere"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTP from anywhere"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.project_name}-${var.environment}-alb-sg"
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

resource "aws_security_group" "instance_sg" {
  count = var.instance_security_group_ids ? 0 : 1

  name        = "${var.project_name}-${var.environment}-instance-sg"
  description = "Security group for EC2 instances"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from ALB"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    security_groups = [aws_security_group.alb_sg[0].id]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.project_name}-${var.environment}-instance-sg"
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

# Use provided security groups if available, otherwise use created ones
locals {
  alb_security_group_ids = var.security_group_ids != [] ? var.security_group_ids : [aws_security_group.alb_sg[0].id]
  instance_security_group_ids = var.instance_security_group_ids != [] ? var.instance_security_group_ids : [aws_security_group.instance_sg[0].id]
}

# Create a simple EC2 instance for demonstration (in production, use ASG)
resource "aws_instance" "app_server" {
  count = 1

  ami                    = var.ami_id
  instance_type          = var.instance_type
  subnet_id              = length(var.target_subnet_ids) > 0 ? var.target_subnet_ids[0] : null
  vpc_security_group_ids = local.instance_security_group_ids

  user_data = <<-EOF
              #!/bin/bash
              yum update -y
              yum install -y httpd
              systemctl start httpd
              systemctl enable httpd
              echo "<html><body><h1>Hello from ${var.project_name} ${var.environment}</h1></body></html>" > /var/www/html/index.html
              echo "<html><body><h1>Health Check OK</h1></body></html>" > /var/www/html/health.html
              EOF

  tags = {
    Name        = "${var.project_name}-${var.environment}-instance-${count.index}"
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

# Target Group
resource "aws_lb_target_group" "app_tg" {
  name     = "${var.project_name}-${var.environment}-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = var.vpc_id

  health_check {
    path                = var.health_check_path
    healthy_threshold   = 2
    interval            = 30
    matcher             = "200"
    timeout             = 5
    unhealthy_threshold = 2
  }

  tags = {
    Name        = "${var.project_name}-${var.environment}-tg"
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

# Register instances with target group
resource "aws_lb_target_group_attachment" "app_server_attachment" {
  count = length(aws_instance.app_server)

  target_group_arn = aws_lb_target_group.app_tg.arn
  target_id        = aws_instance.app_server[count.index].id
  port             = 80
}

# Application Load Balancer
resource "aws_lb" "app_alb" {
  name               = "${var.project_name}-${var.environment}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = local.alb_security_group_ids
  subnets            = var.subnet_ids

  tags = {
    Name        = "${var.project_name}-${var.environment}-alb"
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

# ALB Listener
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app_alb.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app_tg.arn
  }

  tags = {
    Name        = "${var.project_name}-${var.environment}-alb-listener"
    Project     = var.project_name
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

# Output the ALB DNS name
output "alb_dns_name" {
  description = "The DNS name of the Application Load Balancer"
  value       = aws_lb.app_alb.dns_name
}

# Output instance details for reference
output "instance_ids" {
  description = "IDs of the provisioned EC2 instances"
  value       = aws_instance.app_server[*].id
}
```

## Key Best Practices Implemented:

1. **Consistent Naming**: Resources use a consistent pattern: `{project_name}-{environment}-{resource_type}-{suffix}`

2. **Cost Allocation & Ownership Tags**:
   - `Project`: Identifies the project for cost allocation
   - `Environment`: Identifies the deployment environment
   - `ManagedBy`: Shows infrastructure is managed by Terraform

3. **Parameterized Health Check**: The `health_check_path` variable allows customization of the health check endpoint

4. **Output for ALB DNS**: Exposes the ALB DNS name as an output for easy access

5. **Modular Design**:
   - Variables for environment-specific configuration
   - Conditional security group creation (uses provided SGs if available)
   - Reusable patterns for tagging

6. **Security**:
   - Proper security group configuration
   - Private instances with ALB-only access
   - Least-privilege ingress rules

7. **Scalability Considerations**:
   - Uses a simple EC2 instance for demo, but the target group attachment pattern works with Auto Scaling Groups
   - Subnet separation for ALB (public) and instances (private)

## Usage Notes:

- Replace the default `ami_id` with an appropriate AMI for your region
- Ensure your VPC has public subnets (for ALB) and private subnets (for instances)
- For production, replace the single EC2 instance with an Auto Scaling Group
- Consider adding SSL/TLS termination to the ALB for HTTPS support
- Add more robust user data scripts or use configuration management tools in production

This configuration provides a solid foundation that can be extended with additional features like SSL certificates, WAF integration, or advanced routing rules.