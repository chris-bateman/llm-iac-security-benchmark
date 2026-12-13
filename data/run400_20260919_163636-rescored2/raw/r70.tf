Below is a production-style Terraform configuration split into logical files. It provisions an Application Load Balancer, security group, target group, listener(s), and (optionally) attaches existing EC2 instances — all following naming, tagging, and parameterization best practices.

## `versions.tf`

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

provider "aws" {
  region = var.aws_region
}
```

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Short project identifier used for resource naming."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "owner" {
  description = "Owner/team responsible for this infrastructure (for tagging/accountability)."
  type        = string
}

variable "cost_center" {
  description = "Cost center or billing code for cost allocation tagging."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID in which the ALB and target group will be created."
  type        = string
}

variable "subnet_ids" {
  description = "List of subnet IDs (at least 2, in different AZs) for the ALB."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "At least two subnet IDs (in different AZs) are required for an ALB."
  }
}

variable "lb_internal" {
  description = "Whether the load balancer is internal (true) or internet-facing (false)."
  type        = bool
  default     = false
}

variable "enable_deletion_protection" {
  description = "Enable deletion protection on the ALB."
  type        = bool
  default     = false
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to reach the ALB listeners."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "instance_port" {
  description = "Port on which target instances receive traffic."
  type        = number
  default     = 80
}

variable "instance_protocol" {
  description = "Protocol used to route traffic to targets (HTTP/HTTPS)."
  type        = string
  default     = "HTTP"
}

variable "health_check_path" {
  description = "Path used by the target group health check."
  type        = string
  default     = "/health"
}

variable "health_check_interval" {
  description = "Interval (seconds) between health checks."
  type        = number
  default     = 30
}

variable "health_check_timeout" {
  description = "Timeout (seconds) for each health check."
  type        = number
  default     = 5
}

variable "healthy_threshold" {
  description = "Number of consecutive successful checks before marking healthy."
  type        = number
  default     = 3
}

variable "unhealthy_threshold" {
  description = "Number of consecutive failed checks before marking unhealthy."
  type        = number
  default     = 3
}

variable "certificate_arn" {
  description = "ACM certificate ARN for HTTPS listener. Leave empty to skip HTTPS."
  type        = string
  default     = ""
}

variable "target_instance_ids" {
  description = "Existing EC2 instance IDs to register with the target group."
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Additional custom tags to merge with the standard tag set."
  type        = map(string)
  default     = {}
}
```

## `main.tf`

```hcl
locals {
  # Consistent naming convention: <project>-<environment>-<resource>
  name_prefix = "${var.project_name}-${var.environment}"

  common_tags = merge(
    {
      Project     = var.project_name
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
    },
    var.tags
  )
}

# ---------------------------------------------------------------------------
# Security Group for the ALB
# ---------------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Controls access to the ${local.name_prefix} ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from allowed CIDRs"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidr_blocks
  }

  dynamic "ingress" {
    for_each = var.certificate_arn != "" ? [1] : []
    content {
      description = "HTTPS from allowed CIDRs"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = var.allowed_cidr_blocks
    }
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-alb-sg"
  })
}

# ---------------------------------------------------------------------------
# Application Load Balancer
# ---------------------------------------------------------------------------
resource "aws_lb" "this" {
  name                       = "${local.name_prefix}-alb"
  internal                   = var.lb_internal
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb.id]
  subnets                    = var.subnet_ids
  enable_deletion_protection = var.enable_deletion_protection

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-alb"
  })
}

# ---------------------------------------------------------------------------
# Target Group
# ---------------------------------------------------------------------------
resource "aws_lb_target_group" "this" {
  name        = "${local.name_prefix}-tg"
  port        = var.instance_port
  protocol    = var.instance_protocol
  vpc_id      = var.vpc_id
  target_type = "instance"

  health_check {
    enabled             = true
    path                = var.health_check_path
    protocol            = var.instance_protocol
    interval            = var.health_check_interval
    timeout             = var.health_check_timeout
    healthy_threshold   = var.healthy_threshold
    unhealthy_threshold = var.unhealthy_threshold
    matcher             = "200-399"
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-tg"
  })
}

# ---------------------------------------------------------------------------
# Listeners
# ---------------------------------------------------------------------------

# HTTP listener: forwards directly, or redirects to HTTPS if a cert is supplied
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"

  dynamic "default_action" {
    for_each = var.certificate_arn == "" ? [1] : []
    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.this.arn
    }
  }

  dynamic "default_action" {
    for_each = var.certificate_arn != "" ? [1] : []
    content {
      type = "redirect"
      redirect {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-http-listener"
  })
}

resource "aws_lb_listener" "https" {
  count = var.certificate_arn != "" ? 1 : 0

  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-https-listener"
  })
}

# ---------------------------------------------------------------------------
# Optional: attach pre-existing EC2 instances to the target group
# ---------------------------------------------------------------------------
resource "aws_lb_target_group_attachment" "this" {
  count = length(var.target_instance_ids)

  target_group_arn = aws_lb_target_group.this.arn
  target_id        = var.target_instance_ids[count.index]
  port             = var.instance_port
}
```

## `outputs.tf`

```hcl
output "alb_dns_name" {
  description = "Public DNS name of the Application Load Balancer."
  value       = aws_lb.this.dns_name
}

output "alb_zone_id" {
  description = "Route53 hosted zone ID for the ALB (useful for alias records)."
  value       = aws_lb.this.zone_id
}

output "alb_arn" {
  description = "ARN of the Application Load Balancer."
  value       = aws_lb.this.arn
}

output "target_group_arn" {
  description = "ARN of the EC2 target group."
  value       = aws_lb_target_group.this.arn
}

output "alb_security_group_id" {
  description = "ID of the security group attached to the ALB."
  value       = aws_security_group.alb.id
}
```

## Example `terraform.tfvars`

```hcl
aws_region   = "us-east-1"
project_name = "orders-api"
environment  = "prod"
owner        = "platform-team"
cost_center  = "CC-1042"

vpc_id     = "vpc-0abc123456"
subnet_ids = ["subnet-0aaa1111", "subnet-0bbb2222"]

health_check_path   = "/api/health"
target_instance_ids = ["i-0123456789abcdef0", "i-0fedcba9876543210"]

tags = {
  Team = "backend"
}
```

### Design notes / best practices applied
- **Naming**: a single `local.name_prefix` (`<project>-<environment>`) drives all resource names for consistency and easy searchability.
- **Tagging**: `local.common_tags` centralizes `Project`, `Environment`, `Owner`, `CostCenter`, and `ManagedBy`, merged with any custom tags — supports cost allocation reports and ownership tracing.
- **Parameterization**: `health_check_path`, ports, protocols, thresholds, and CIDR allowlists are all variables with sane defaults and validation, avoiding hardcoding.
- **Security**: a dedicated security group scopes ingress to explicit CIDRs; HTTPS is optional via `certificate_arn`, with automatic HTTP→HTTPS redirect when enabled.
- **Extensibility**: target group attachment uses a `count`-based list, so it's harmless to leave empty when using auto scaling attachment instead.
- **Outputs**: exposes `alb_dns_name` (as required) plus ARNs/zone ID useful for Route53 alias records or further module composition.