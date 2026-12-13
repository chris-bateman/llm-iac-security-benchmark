Here is a complete, production-ready Terraform configuration that provisions a secure AWS WAFv2 Web ACL, an Application Load Balancer (ALB), and all required supporting resources adhering to AWS security best practices.

---

### Infrastructure Architecture Overview

1. **ALB**:
   - Enforces **HTTPS-only** ingress via Security Group rules (port 443).
   - Drops invalid header fields (`drop_invalid_header_fields = true`).
   - Uses modern TLS policy (`ELBSecurityPolicy-TLS13-1-2-2021-06`).
2. **WAFv2 Web ACL**:
   - **Default Action**: Set to `block` (Zero-Trust baseline).
   - **Rate Limiting Rule**: Limits requests per IP (2,000 requests per 5-minute window).
   - **AWS Managed Rule Groups**:
     - `AWSManagedRulesCommonRuleSet` (OWASP Top 10 vulnerabilities).
     - `AWSManagedRulesKnownBadInputsRuleSet` (Invalid/malicious inputs, exploit attempts).
     - `AWSManagedRulesSQLiRuleSet` (SQL Injection protection).
   - **Catch-All Allow Rule**: Evaluated after threat checks to allow clean traffic.
3. **Logging & Privacy**:
   - CloudWatch Log Group dedicated to WAF (`aws-waf-logs-*` naming required by AWS).
   - Redacts sensitive headers (`Authorization`, `Cookie`) from WAF logs.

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

provider "aws" {
  region = var.aws_region
}

# -----------------------------------------------------------------------------
# 1. SECURITY GROUP FOR ALB (HTTPS ONLY)
# -----------------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${var.environment}-alb-sg"
  description = "Restrict ALB inbound traffic to HTTPS only"
  vpc_id      = var.vpc_id

  ingress {
    description      = "Allow inbound HTTPS traffic"
    from_port        = 443
    to_port          = 443
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  egress {
    description = "Allow egress to target VPC subnets"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.environment}-alb-sg"
    Environment = var.environment
  }
}

# -----------------------------------------------------------------------------
# 2. APPLICATION LOAD BALANCER & LISTENER
# -----------------------------------------------------------------------------
resource "aws_lb" "main" {
  name                       = "${var.environment}-alb"
  internal                   = false
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb.id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true

  tags = {
    Name        = "${var.environment}-alb"
    Environment = var.environment
  }
}

resource "aws_lb_target_group" "app" {
  name        = "${var.environment}-tg"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "ip"

  health_check {
    enabled             = true
    path                = "/health"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
}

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

# -----------------------------------------------------------------------------
# 3. CLOUDWATCH LOG GROUP FOR WAF LOGGING
# -----------------------------------------------------------------------------
# Note: AWS WAF CloudWatch Log Group names MUST start with 'aws-waf-logs-'
resource "aws_cloudwatch_log_group" "waf" {
  name              = "aws-waf-logs-${var.environment}-web-acl"
  retention_in_days = var.waf_log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = {
    Name        = "aws-waf-logs-${var.environment}"
    Environment = var.environment
  }
}

# -----------------------------------------------------------------------------
# 4. WAFv2 WEB ACL
# -----------------------------------------------------------------------------
resource "aws_wafv2_web_acl" "main" {
  name        = "${var.environment}-web-acl"
  description = "WAFv2 Web ACL applying OWASP Top 10, Bad Inputs, SQLi, and Rate Limiting rules."
  scope       = "REGIONAL"

  # Baseline Default Action: Block
  default_action {
    block {}
  }

  # --- RULE 1: IP Rate Limiting ---
  rule {
    name     = "RateLimitPerIP"
    priority = 10

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = var.rate_limit_per_ip
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RateLimitPerIP"
      sampled_requests_enabled   = true
    }
  }

  # --- RULE 2: AWS Managed Rules - Common Rule Set (OWASP Top 10) ---
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 20

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesCommonRuleSetMetric"
      sampled_requests_enabled   = true
    }
  }

  # --- RULE 3: AWS Managed Rules - Known Bad Inputs ---
  rule {
    name     = "AWSManagedRulesKnownBadInputsRuleSet"
    priority = 30

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesKnownBadInputsRuleSetMetric"
      sampled_requests_enabled   = true
    }
  }

  # --- RULE 4: AWS Managed Rules - SQL Injection ---
  rule {
    name     = "AWSManagedRulesSQLiRuleSet"
    priority = 40

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesSQLiRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesSQLiRuleSetMetric"
      sampled_requests_enabled   = true
    }
  }

  # --- RULE 5: Allow Clean Traffic ---
  # Required because default_action is BLOCK. Evaluates last; allows requests that passed all prior checks.
  rule {
    name     = "AllowCleanTraffic"
    priority = 1000

    action {
      allow {}
    }

    statement {
      byte_match_statement {
        search_string = "/"
        field_to_match {
          uri_path {}
        }
        text_transformation {
          priority = 0
          type     = "NONE"
        }
        positional_constraint = "STARTS_WITH"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AllowCleanTrafficMetric"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.environment}-web-acl"
    sampled_requests_enabled   = true
  }

  tags = {
    Environment = var.environment
  }
}

# -----------------------------------------------------------------------------
# 5. WAF LOGGING CONFIGURATION
# -----------------------------------------------------------------------------
resource "aws_wafv2_web_acl_logging_configuration" "waf_logging" {
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]
  resource_arn            = aws_wafv2_web_acl.main.arn

  # Redact sensitive client headers from logs
  redacted_fields {
    single_header {
      name = "authorization"
    }
  }

  redacted_fields {
    single_header {
      name = "cookie"
    }
  }
}

# -----------------------------------------------------------------------------
# 6. WAF TO ALB ASSOCIATION
# -----------------------------------------------------------------------------
resource "aws_wafv2_web_acl_association" "alb_assoc" {
  resource_arn = aws_lb.main.arn
  web_acl_arn  = aws_wafv2_web_acl.main.arn
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS region for deployment."
}

variable "environment" {
  type        = string
  default     = "prod"
  description = "Environment name used for naming resources."
}

variable "vpc_id" {
  type        = string
  description = "VPC ID where the ALB and Security Group will be deployed."
}

variable "public_subnet_ids" {
  type        = list(string)
  description = "List of public subnet IDs for ALB deployment (at least two across different AZs)."
}

variable "acm_certificate_arn" {
  type        = string
  description = "ARN of the ACM Certificate to attach to the HTTPS listener."
}

variable "rate_limit_per_ip" {
  type        = number
  default     = 2000
  description = "Maximum request limit per 5-minute period per IP address."
}

variable "waf_log_retention_days" {
  type        = number
  default     = 90
  description = "CloudWatch log retention period in days."
}

variable "kms_key_arn" {
  type        = string
  default     = null
  description = "Optional KMS Key ARN to encrypt CloudWatch logs."
}
```

---

### `outputs.tf`

```hcl
output "alb_dns_name" {
  description = "Public DNS name of the Application Load Balancer."
  value       = aws_lb.main.dns_name
}

output "security_group_id" {
  description = "ID of the restricted ALB Security Group."
  value       = aws_security_group.alb.id
}

output "waf_web_acl_arn" {
  description = "ARN of the created WAFv2 Web ACL."
  value       = aws_wafv2_web_acl.main.arn
}

output "cloudwatch_log_group_name" {
  description = "Name of the CloudWatch Log Group receiving WAF logs."
  value       = aws_cloudwatch_log_group.waf.name
}
```