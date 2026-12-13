Great request — here’s a clean, production-style Terraform example that provisions:

- an **Application Load Balancer (ALB)**
- an **EC2 instance target group**
- an **HTTP listener forwarding to the target group**
- **consistent naming**
- **common tagging** (cost allocation + ownership)
- **parameterised health check path**
- **output of ALB DNS name**

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

locals {
  # Consistent naming prefix across resources
  name_prefix = "${var.project}-${var.environment}"

  # Baseline/common tags
  common_tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
    },
    var.tags
  )
}

resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Security group for ${local.name_prefix} ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "Allow HTTP from allowed CIDRs"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.allowed_ingress_cidrs
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-alb-sg"
  })
}

resource "aws_lb" "app" {
  name               = substr("${local.name_prefix}-alb", 0, 32) # ALB name max length
  load_balancer_type = "application"
  internal           = false
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.public_subnet_ids

  enable_deletion_protection = var.enable_deletion_protection

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-alb"
  })
}

resource "aws_lb_target_group" "ec2" {
  name        = substr("${local.name_prefix}-tg", 0, 32) # TG name max length
  port        = var.target_group_port
  protocol    = "HTTP"
  target_type = "instance"
  vpc_id      = var.vpc_id

  health_check {
    enabled             = true
    path                = var.health_check_path
    protocol            = "HTTP"
    matcher             = "200-399"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-tg"
  })
}

resource "aws_lb_target_group_attachment" "ec2_attachments" {
  for_each = toset(var.target_instance_ids)

  target_group_arn = aws_lb_target_group.ec2.arn
  target_id        = each.value
  port             = var.target_group_port
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ec2.arn
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-http-listener"
  })
}
```

---

### `variables.tf`

```hcl
variable "project" {
  description = "Project/application name used in resource naming."
  type        = string
}

variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)."
  type        = string
}

variable "owner" {
  description = "Owning team or person for accountability."
  type        = string
}

variable "cost_center" {
  description = "Cost allocation identifier."
  type        = string
}

variable "tags" {
  description = "Additional tags to merge with common tags."
  type        = map(string)
  default     = {}
}

variable "vpc_id" {
  description = "VPC ID where ALB and target group are created."
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnet IDs for ALB placement."
  type        = list(string)
}

variable "allowed_ingress_cidrs" {
  description = "CIDR blocks allowed to access ALB on HTTP."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "target_instance_ids" {
  description = "EC2 instance IDs to register in the target group."
  type        = list(string)
}

variable "target_group_port" {
  description = "Port on target EC2 instances for traffic and health checks."
  type        = number
  default     = 80
}

variable "health_check_path" {
  description = "HTTP path used by ALB target group health checks."
  type        = string
  default     = "/health"
}

variable "enable_deletion_protection" {
  description = "Enable deletion protection on ALB."
  type        = bool
  default     = true
}
```

---

### `outputs.tf`

```hcl
output "alb_dns_name" {
  description = "DNS name of the Application Load Balancer."
  value       = aws_lb.app.dns_name
}

output "alb_arn" {
  description = "ARN of the Application Load Balancer."
  value       = aws_lb.app.arn
}

output "target_group_arn" {
  description = "ARN of the EC2 target group."
  value       = aws_lb_target_group.ec2.arn
}
```

---

If you want, I can also provide:
- an **HTTPS/TLS version** (ACM cert + port 443 listener),
- a **module version** (`modules/alb`) with an example root usage,
- or a version integrated with **Auto Scaling Group** instead of static instance IDs.