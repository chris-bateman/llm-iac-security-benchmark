Absolutely — below is a production-ready Terraform baseline for a **secure public Application Load Balancer** routing traffic to an **EC2-based ticket-search service**, aligned with common internal security controls (TLS enforcement, least-privilege SGs, access logging, deletion protection, private app ingress via ALB only).

> Assumptions:
> - VPC and subnets already exist.
> - EC2 instances for `ticket-search` already exist.
> - ACM certificate already exists in the same region.
> - Optional WAFv2 Web ACL ARN can be provided.

---

### `main.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

data "aws_caller_identity" "current" {}

locals {
  name_prefix = "copperleaf-ticket-search"
  common_tags = merge(
    {
      Project     = "ticket-search"
      Environment = var.environment
      ManagedBy   = "terraform"
      Owner       = "platform-engineering"
      Company     = "Copperleaf Events"
    },
    var.tags
  )
}

# -----------------------------------------------------------------------------
# S3 bucket for ALB access logs (private + encrypted + blocked public access)
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "alb_logs" {
  bucket        = var.alb_logs_bucket_name
  force_destroy = false

  tags = local.common_tags
}

resource "aws_s3_bucket_ownership_controls" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  rule {
    object_ownership = "BucketOwnerPreferred"
  }
}

resource "aws_s3_bucket_public_access_block" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AWSLogDeliveryWrite"
        Effect = "Allow"
        Principal = {
          Service = "logdelivery.elasticloadbalancing.amazonaws.com"
        }
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.alb_logs.arn}/${var.alb_logs_prefix}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
        Condition = {
          StringEquals = {
            "s3:x-amz-acl" = "bucket-owner-full-control"
          }
        }
      },
      {
        Sid    = "AWSLogDeliveryCheck"
        Effect = "Allow"
        Principal = {
          Service = "logdelivery.elasticloadbalancing.amazonaws.com"
        }
        Action   = "s3:GetBucketAcl"
        Resource = aws_s3_bucket.alb_logs.arn
      }
    ]
  })
}

# -----------------------------------------------------------------------------
# Security Groups
# -----------------------------------------------------------------------------
resource "aws_security_group" "alb_sg" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Public ALB SG for ticket-search"
  vpc_id      = var.vpc_id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-alb-sg" })
}

resource "aws_vpc_security_group_ingress_rule" "alb_http_ingress" {
  security_group_id = aws_security_group.alb_sg.id
  description       = "Allow HTTP for redirect to HTTPS"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "alb_https_ingress" {
  security_group_id = aws_security_group.alb_sg.id
  description       = "Allow HTTPS from internet"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_security_group" "app_sg" {
  name        = "${local.name_prefix}-app-sg"
  description = "App SG for EC2 ticket-search nodes (allow only ALB)"
  vpc_id      = var.vpc_id

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-app-sg" })
}

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app_sg.id
  description                  = "Allow ALB to reach app"
  from_port                    = var.app_port
  to_port                      = var.app_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.alb_sg.id
}

resource "aws_vpc_security_group_egress_rule" "alb_to_app_egress" {
  security_group_id            = aws_security_group.alb_sg.id
  description                  = "ALB egress only to app SG on service port"
  from_port                    = var.app_port
  to_port                      = var.app_port
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.app_sg.id
}

# App egress (tighten further if you know exact dependencies)
resource "aws_vpc_security_group_egress_rule" "app_egress_all" {
  security_group_id = aws_security_group.app_sg.id
  description       = "App outbound traffic"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# -----------------------------------------------------------------------------
# ALB + Target Group + Listeners
# -----------------------------------------------------------------------------
resource "aws_lb" "ticket_search" {
  name               = "${local.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = var.public_subnet_ids

  enable_deletion_protection       = true
  drop_invalid_header_fields       = true
  desync_mitigation_mode           = "strictest"
  idle_timeout                     = 60
  enable_http2                     = true
  enable_cross_zone_load_balancing = true

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.id
    prefix  = var.alb_logs_prefix
    enabled = true
  }

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-alb" })
}

resource "aws_lb_target_group" "ticket_search" {
  name        = "${local.name_prefix}-tg"
  vpc_id      = var.vpc_id
  target_type = "instance"
  protocol    = "HTTP"
  port        = var.app_port

  deregistration_delay = 30

  health_check {
    enabled             = true
    protocol            = "HTTP"
    path                = var.health_check_path
    matcher             = "200-399"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }

  tags = merge(local.common_tags, { Name = "${local.name_prefix}-tg" })
}

resource "aws_lb_target_group_attachment" "ticket_search_instances" {
  for_each         = toset(var.ticket_search_instance_ids)
  target_group_arn = aws_lb_target_group.ticket_search.arn
  target_id        = each.value
  port             = var.app_port
}

resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.ticket_search.arn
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

resource "aws_lb_listener" "https_forward" {
  load_balancer_arn = aws_lb.ticket_search.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ticket_search.arn
  }
}

# Optional WAF association
resource "aws_wafv2_web_acl_association" "alb" {
  count        = var.waf_web_acl_arn == null ? 0 : 1
  resource_arn = aws_lb.ticket_search.arn
  web_acl_arn  = var.waf_web_acl_arn
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  description = "AWS region"
  default     = "sa-east-1"
}

variable "environment" {
  type        = string
  description = "Environment name (e.g., prod, staging)"
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where ALB and app SGs are created"
}

variable "public_subnet_ids" {
  type        = list(string)
  description = "Public subnet IDs for internet-facing ALB (>= 2 AZs recommended)"
}

variable "acm_certificate_arn" {
  type        = string
  description = "ACM certificate ARN for HTTPS listener"
}

variable "ticket_search_instance_ids" {
  type        = list(string)
  description = "EC2 instance IDs running the ticket-search service"
}

variable "app_port" {
  type        = number
  description = "Application port on ticket-search EC2 instances"
  default     = 8080
}

variable "health_check_path" {
  type        = string
  description = "Health check endpoint path"
  default     = "/health"
}

variable "alb_logs_bucket_name" {
  type        = string
  description = "Unique S3 bucket name for ALB access logs"
}

variable "alb_logs_prefix" {
  type        = string
  description = "S3 prefix for ALB access logs"
  default     = "alb/ticket-search"
}

variable "waf_web_acl_arn" {
  type        = string
  description = "Optional WAFv2 Web ACL ARN"
  default     = null
}

variable "tags" {
  type        = map(string)
  description = "Additional tags"
  default     = {}
}
```

---

### `outputs.tf`

```hcl
output "alb_dns_name" {
  description = "Public DNS name of the ALB"
  value       = aws_lb.ticket_search.dns_name
}

output "alb_arn" {
  description = "ARN of the ALB"
  value       = aws_lb.ticket_search.arn
}

output "target_group_arn" {
  description = "ARN of the ticket-search target group"
  value       = aws_lb_target_group.ticket_search.arn
}

output "alb_security_group_id" {
  description = "Security group ID attached to ALB"
  value       = aws_security_group.alb_sg.id
}

output "app_security_group_id" {
  description = "Security group ID to attach to ticket-search EC2 instances"
  value       = aws_security_group.app_sg.id
}
```

---

If you want, I can also provide:
1. a version that integrates with an Auto Scaling Group instead of static instance IDs, or  
2. a reusable module layout (`modules/alb_service`) for Copperleaf’s other services.