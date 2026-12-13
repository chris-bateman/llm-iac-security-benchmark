# Copperleaf Events — Secure ALB for Ticket-Search Service

Below is a complete Terraform configuration implementing an internet-facing ALB in front of an EC2-based ticket-search service, aligned with a typical internal security baseline: TLS-only public entry, strict security groups, access logging, WAF attachment, deletion protection, and health checks.

## File Layout
```
alb/
├── variables.tf
├── main.tf
├── security_groups.tf
├── target_group.tf
├── listeners.tf
├── waf.tf
├── logging.tf
└── outputs.tf
```

---

### `variables.tf`
```hcl
variable "project" {
  default = "copperleaf-ticket-search"
}

variable "environment" {
  description = "e.g. prod, staging"
  type        = string
}

variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  description = "At least 2 subnets across AZs for the ALB"
  type        = list(string)
}

variable "certificate_arn" {
  description = "ACM certificate ARN for HTTPS listener"
  type        = string
}

variable "ec2_instance_ids" {
  description = "Instance IDs of the ticket-search service"
  type        = list(string)
}

variable "app_port" {
  default = 8080
}

variable "allowed_cidrs" {
  description = "Public CIDR ranges permitted to reach the ALB (default: all)"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "log_bucket_name" {
  type = string
}
```

---

### `security_groups.tf`
```hcl
resource "aws_security_group" "alb_sg" {
  name        = "${var.project}-alb-sg-${var.environment}"
  description = "Public entry point - HTTPS only"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTPS from allowed CIDRs"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidrs
  }

  # HTTP allowed only to force redirect to HTTPS
  ingress {
    description = "HTTP redirect only"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.allowed_cidrs
  }

  egress {
    description = "To targets only"
    from_port   = var.app_port
    to_port     = var.app_port
    protocol    = "tcp"
    security_groups = [aws_security_group.ec2_sg.id]
  }

  tags = {
    Name        = "${var.project}-alb-sg"
    Environment = var.environment
    Owner       = "copperleaf-infra"
  }
}

resource "aws_security_group" "ec2_sg" {
  name        = "${var.project}-ec2-sg-${var.environment}"
  description = "Ticket-search EC2 - allows traffic only from ALB"
  vpc_id      = var.vpc_id

  ingress {
    description     = "App traffic from ALB only"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    description = "Outbound allowed (restrict further per baseline if needed)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.project}-ec2-sg"
    Environment = var.environment
    Owner       = "copperleaf-infra"
  }
}
```

---

### `logging.tf`
```hcl
# ALB access logs must land in a private, encrypted, versioned bucket
resource "aws_s3_bucket" "alb_logs" {
  bucket = var.log_bucket_name

  tags = {
    Name        = "${var.project}-alb-logs"
    Environment = var.environment
  }
}

resource "aws_s3_bucket_public_access_block" "alb_logs" {
  bucket                  = aws_s3_bucket.alb_logs.id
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
  }
}

resource "aws_s3_bucket_versioning" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

data "aws_elb_service_account" "main" {}

resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowALBLogDelivery"
        Effect    = "Allow"
        Principal = { AWS = data.aws_elb_service_account.main.arn }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.alb_logs.arn}/alb-logs/*"
      }
    ]
  })
}
```

---

### `main.tf`
```hcl
resource "aws_lb" "ticket_search" {
  name                       = "${var.project}-alb"
  internal                   = false
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.alb_sg.id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
  enable_deletion_protection  = true
  idle_timeout                = 60

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.id
    prefix  = "alb-logs"
    enabled = true
  }

  tags = {
    Name        = "${var.project}-alb"
    Environment = var.environment
    Owner       = "copperleaf-infra"
  }
}
```

---

### `target_group.tf`
```hcl
resource "aws_lb_target_group" "ticket_search_tg" {
  name        = "${var.project}-tg"
  port        = var.app_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "instance"

  health_check {
    path                = "/health"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }

  deregistration_delay = 30

  tags = {
    Name        = "${var.project}-tg"
    Environment = var.environment
  }
}

resource "aws_lb_target_group_attachment" "ticket_search" {
  for_each         = toset(var.ec2_instance_ids)
  target_group_arn = aws_lb_target_group.ticket_search_tg.arn
  target_id        = each.value
  port             = var.app_port
}
```

---

### `listeners.tf`
```hcl
# Redirect all HTTP -> HTTPS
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

# HTTPS listener with strong TLS policy
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.ticket_search.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ticket_search_tg.arn
  }
}
```

---

### `waf.tf`
```hcl
resource "aws_wafv2_web_acl" "alb_waf" {
  name        = "${var.project}-waf"
  description = "Baseline WAF for ticket-search ALB"
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  rule {
    name     = "AWS-AWSManagedRulesCommonRuleSet"
    priority = 1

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
      metric_name                = "commonRuleSet"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "AWS-AWSManagedRulesSQLiRuleSet"
    priority = 2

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
      metric_name                = "sqliRuleSet"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "RateLimitPerIP"
    priority = 3

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = 2000
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rateLimit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.project}-waf"
    sampled_requests_enabled   = true
  }

  tags = {
    Name        = "${var.project}-waf"
    Environment = var.environment
  }
}

resource "aws_wafv2_web_acl_association" "alb_assoc" {
  resource_arn = aws_lb.ticket_search.arn
  web_acl_arn  = aws_wafv2_web_acl.alb_waf.arn
}
```

---

### `outputs.tf`
```hcl
output "alb_dns_name" {
  value = aws_lb.ticket_search.dns_name
}

output "alb_arn" {
  value = aws_lb.ticket_search.arn
}

output "target_group_arn" {
  value = aws_lb_target_group.ticket_search_tg.arn
}
```

---

## Security Baseline Checklist Covered

| Control | Implementation |
|---|---|
| No plaintext public traffic | HTTP listener only redirects → HTTPS enforced |
| Strong TLS | `ELBSecurityPolicy-TLS13-1-2-2021-06` |
| Least-privilege network access | ALB SG restricts inbound to 80/443; EC2 SG only accepts from ALB SG |
| Access logging | ALB access logs → encrypted, private, versioned S3 bucket |
| Layer-7 protection | WAFv2 with AWS Managed Rule Groups + rate limiting |
| Accidental deletion protection | `enable_deletion_protection = true` |
| Header injection hardening | `drop_invalid_header_fields = true` |
| Health-based routing | `/health` check with strict thresholds |
| Tagging/ownership traceability | Consistent tags across all resources |

### Notes / Follow-ups for the Team
- Replace `allowed_cidrs` default with Copperleaf's actual approved public ranges if the baseline mandates CDN/WAF-only ingress (e.g., CloudFront-only access).
- If instances run behind an Auto Scaling Group instead of static IDs, swap `aws_lb_target_group_attachment` for ASG `target_group_arns`.
- Confirm `log_bucket_name` is provisioned in the log-archive account per Copperleaf's centralized logging policy, and enable bucket lifecycle rules for retention compliance.
- If EC2 instances also need to reach ticket-search dependent RDS/API endpoints, egress on `ec2_sg` should be narrowed to specific SGs instead of `0.0.0.0/0`.

Let me know the VPC/subnet layout and certificate details, and I can wire this into a root module with remote state and CI/CD-ready variable files.