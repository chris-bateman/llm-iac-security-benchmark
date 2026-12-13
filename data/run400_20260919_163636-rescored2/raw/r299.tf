```hcl
############################################
# versions.tf
############################################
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

############################################
# variables.tf
############################################
variable "aws_region" {
  description = "AWS region for all resources"
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix for resource naming"
  type        = string
  default     = "secure-app"
}

variable "vpc_id" {
  description = "VPC ID for ALB/Target Group"
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR (used for restricted ALB egress)"
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnet IDs for ALB"
  type        = list(string)
}

variable "certificate_arn" {
  description = "ACM certificate ARN for HTTPS listener"
  type        = string
}

variable "allowed_alb_ingress_cidrs" {
  description = "CIDRs allowed to connect to ALB over HTTPS"
  type        = list(string)
  default     = ["0.0.0.0/0"] # tighten in production if possible
}

variable "allowed_waf_client_cidrs" {
  description = "CIDRs explicitly allowed by WAF (default action is block)"
  type        = list(string)
  default     = ["0.0.0.0/0"] # tighten in production if possible
}

variable "target_port" {
  description = "Application target port"
  type        = number
  default     = 443
}

variable "rate_limit_per_5min" {
  description = "Max requests per 5 min per IP before block"
  type        = number
  default     = 2000
}

############################################
# networking + ALB
############################################
resource "aws_security_group" "alb" {
  name        = "${var.name_prefix}-alb-sg"
  description = "ALB SG: HTTPS ingress only"
  vpc_id      = var.vpc_id

  # HTTPS ONLY ingress (no HTTP/80)
  ingress {
    description = "HTTPS ingress"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.allowed_alb_ingress_cidrs
  }

  # Restrict egress to VPC only (least privilege vs 0.0.0.0/0)
  egress {
    description = "Egress to VPC targets"
    from_port   = var.target_port
    to_port     = var.target_port
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = {
    Name = "${var.name_prefix}-alb-sg"
  }
}

resource "aws_lb" "app" {
  name               = "${var.name_prefix}-alb"
  load_balancer_type = "application"
  internal           = false
  subnets            = var.public_subnet_ids
  security_groups    = [aws_security_group.alb.id]

  drop_invalid_header_fields = true
  enable_deletion_protection = true

  tags = {
    Name = "${var.name_prefix}-alb"
  }
}

resource "aws_lb_target_group" "app" {
  name        = "${var.name_prefix}-tg"
  port        = var.target_port
  protocol    = "HTTPS"
  target_type = "ip"
  vpc_id      = var.vpc_id

  health_check {
    protocol            = "HTTPS"
    path                = "/"
    matcher             = "200-399"
    healthy_threshold   = 3
    unhealthy_threshold = 3
    interval            = 30
  }

  tags = {
    Name = "${var.name_prefix}-tg"
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

############################################
# WAF logging (CloudWatch Logs)
############################################
resource "aws_kms_key" "waf_logs" {
  description             = "KMS key for WAF logs"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = {
    Name = "${var.name_prefix}-waf-logs-kms"
  }
}

resource "aws_cloudwatch_log_group" "waf" {
  # WAF requires destination name prefixed with aws-waf-logs-
  name              = "aws-waf-logs-${var.name_prefix}"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.waf_logs.arn

  tags = {
    Name = "${var.name_prefix}-waf-logs"
  }
}

############################################
# WAFv2 Web ACL
############################################
resource "aws_wafv2_ip_set" "allowed_clients" {
  name               = "${var.name_prefix}-allowed-clients"
  description        = "Allowed client CIDRs for explicit allow rule"
  scope              = "REGIONAL"
  ip_address_version = "IPV4"
  addresses          = var.allowed_waf_client_cidrs
}

resource "aws_wafv2_web_acl" "alb" {
  name        = "${var.name_prefix}-web-acl"
  description = "WAFv2 ACL for ALB with managed rules + rate limiting"
  scope       = "REGIONAL"

  # Requested: default action = block
  default_action {
    block {}
  }

  # 1) Rate limiting per source IP
  rule {
    name     = "RateLimitPerIP"
    priority = 10
    action {
      block {}
    }
    statement {
      rate_based_statement {
        aggregate_key_type = "IP"
        limit              = var.rate_limit_per_5min
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RateLimitPerIP"
      sampled_requests_enabled   = true
    }
  }

  # 2) AWS managed common protections (covers broad OWASP-style threats)
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 20
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesCommonRuleSet"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesCommonRuleSet"
      sampled_requests_enabled   = true
    }
  }

  # 3) Known bad inputs
  rule {
    name     = "AWSManagedRulesKnownBadInputsRuleSet"
    priority = 30
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesKnownBadInputsRuleSet"
      sampled_requests_enabled   = true
    }
  }

  # 4) Extra SQLi coverage
  rule {
    name     = "AWSManagedRulesSQLiRuleSet"
    priority = 40
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesSQLiRuleSet"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesSQLiRuleSet"
      sampled_requests_enabled   = true
    }
  }

  # 5) Explicit allow rule (required since default is block)
  rule {
    name     = "AllowTrustedClients"
    priority = 100
    action {
      allow {}
    }
    statement {
      ip_set_reference_statement {
        arn = aws_wafv2_ip_set.allowed_clients.arn
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AllowTrustedClients"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name_prefix}WebACL"
    sampled_requests_enabled   = true
  }

  tags = {
    Name = "${var.name_prefix}-web-acl"
  }
}

resource "aws_wafv2_web_acl_logging_configuration" "alb" {
  resource_arn            = aws_wafv2_web_acl.alb.arn
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]
}

resource "aws_wafv2_web_acl_association" "alb" {
  resource_arn = aws_lb.app.arn
  web_acl_arn  = aws_wafv2_web_acl.alb.arn
}

############################################
# outputs.tf
############################################
output "alb_arn" {
  value = aws_lb.app.arn
}

output "web_acl_arn" {
  value = aws_wafv2_web_acl.alb.arn
}

output "waf_log_group_name" {
  value = aws_cloudwatch_log_group.waf.name
}
```

### Notes
- Because `default_action` is **block**, traffic is only allowed by explicit allow rules (`AllowTrustedClients` in this example).
- Tighten `allowed_alb_ingress_cidrs` and `allowed_waf_client_cidrs` away from `0.0.0.0/0` whenever possible.
- If you prefer S3 logging instead of CloudWatch Logs, I can provide a variant that logs to a dedicated S3 bucket with encryption and bucket policy.