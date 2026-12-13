Here's a secure Terraform configuration that provisions a WAFv2 Web ACL and associates it with an Application Load Balancer (ALB), following AWS security best practices.

```hcl
# ============================================================================
# Variables
# ============================================================================
variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name (e.g., prod, staging)"
  type        = string
}

variable "app_name" {
  description = "Application name"
  type        = string
}

# ============================================================================
# S3 Bucket for WAF Logging (with encryption and access control)
# ============================================================================
resource "aws_s3_bucket" "waf_logs" {
  bucket = "${var.environment}-${var.app_name}-waf-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id

  rule {
    apply_server_side_encryption_configuration {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ============================================================================
# CloudWatch Log Group for WAF Logging (alternative to S3)
# ============================================================================
resource "aws_cloudwatch_log_group" "waf_logs" {
  name              = "/aws/waf/${var.environment}-${var.app_name}-waf-logs"
  retention_in_days = 90
  kms_key_id        = aws_kms_key.waf_logs_key.arn
}

resource "aws_kms_key" "waf_logs_key" {
  description             = "KMS key for WAF log encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "waf_logs_key" {
  name          = "alias/${var.environment}-${var.app_name}-waf-logs-key"
  target_key_id = aws_kms_key.waf_logs_key.key_id
}

resource "aws_cloudwatch_log_resource_policy" "waf_logs" {
  policy_name = "${var.environment}-${var.app_name}-waf-log-policy"

  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "WAFLogDeliveryPolicy"
        Effect = "Allow"
        Principal = {
          Service = "logs.amazonaws.com"
        }
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ]
        Resource = "${aws_cloudwatch_log_group.waf_logs.arn}:*"
      }
    ]
  })
}

# ============================================================================
# WAFv2 Web ACL
# ============================================================================
resource "aws_wafv2_web_acl" "main" {
  name        = "${var.environment}-${var.app_name}-waf-acl"
  description = "WAFv2 Web ACL for ALB protection with OWASP Top 10 and rate limiting"
  scope       = "REGIONAL"

  # Default action: BLOCK (fail-closed)
  default_action {
    block {}
  }

  # Logging configuration (enable both S3 and CloudWatch for redundancy)
  logging_configuration {
    log_destination_configs = [
      aws_cloudwatch_log_group.waf_logs.arn,
      "arn:aws:s3:::${aws_s3_bucket.waf_logs.id}/WAFLogs/"
    ]
    log_format = "COMPRESSED_JSON"
  }

  # ============================================================================
  # Managed Rule Groups (AWS Managed Rules)
  # ============================================================================
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 1

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
        version     = "Version_2.0"

        # Exclude specific rules if needed (e.g., for known false positives)
        # Example: exclude rule "NoUserAgent_HEADER" if your app uses headless clients
        # rule_action_override {
        #   name_to_override = "NoUserAgent_HEADER"
        #   action_to_use {
        #     count {}
        #   }
        # }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesCommonRuleSet"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "AWSManagedRulesKnownBadInputsRuleSet"
    priority = 2

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
        vendor_name = "AWS"
        version     = "Version_2.0"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesKnownBadInputsRuleSet"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "AWSManagedRulesSQLiRuleSet"
    priority = 3

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesSQLiRuleSet"
        vendor_name = "AWS"
        version     = "Version_2.0"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesSQLiRuleSet"
      sampled_requests_enabled   = true
    }
  }

  # ============================================================================
  # Rate-based Rule (to prevent DDoS and brute-force)
  # ============================================================================
  rule {
    name     = "RateLimitRule"
    priority = 10

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = 2000 # Adjust based on expected traffic
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RateLimitRule"
      sampled_requests_enabled   = true
    }
  }

  # ============================================================================
  # Visibility & Tags
  # ============================================================================
  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.environment}-${var.app_name}-waf-metrics"
    sampled_requests_enabled   = true
  }

  tags = {
    Name        = "${var.environment}-${var.app_name}-waf-acl"
    Environment = var.environment
    Application = var.app_name
    ManagedBy   = "Terraform"
  }
}

# ============================================================================
# ALB Security Group (HTTPS only, restrict to WAF)
# ============================================================================
resource "aws_security_group" "alb_sg" {
  name        = "${var.environment}-${var.app_name}-alb-sg"
  description = "Security group for ALB allowing only HTTPS traffic"
  vpc_id      = var.vpc_id

  # Allow HTTPS (port 443) from anywhere (WAF will inspect traffic)
  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  # Allow HTTP to be redirected (optional: if you use redirect listener)
  # ingress {
  #   description = "HTTP from internet (redirect to HTTPS)"
  #   from_port   = 80
  #   to_port     = 80
  #   protocol    = "tcp"
  #   cidr_blocks = ["0.0.0.0/0"]
  #   ipv6_cidr_blocks = ["::/0"]
  # }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name        = "${var.environment}-${var.app_name}-alb-sg"
    Environment = var.environment
    Application = var.app_name
  }
}

# ============================================================================
# Application Load Balancer
# ============================================================================
resource "aws_lb" "main" {
  name               = "${var.environment}-${var.app_name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = var.alb_subnet_ids

  enable_deletion_protection = true
  enable_http2              = true

  # Enforce HTTPS only (redirect HTTP to HTTPS)
  # Note: This requires an HTTP listener with redirect action (handled below)
  tags = {
    Name        = "${var.environment}-${var.app_name}-alb"
    Environment = var.environment
    Application = var.app_name
  }
}

# ============================================================================
# HTTPS Listener (with TLS policy)
# ============================================================================
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS-1-2-2017-01"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.main.arn
  }
}

# ============================================================================
# Optional: HTTP Listener with Redirect to HTTPS (for strict HTTPS enforcement)
# ============================================================================
resource "aws_lb_listener" "http_redirect" {
  count = var.enable_http_redirect ? 1 : 0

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

  tags = {
    Name = "${var.environment}-${var.app_name}-http-redirect-listener"
  }
}

# ============================================================================
# Target Group
# ============================================================================
resource "aws_lb_target_group" "main" {
  name     = "${var.environment}-${var.app_name}-tg"
  port     = 8080
  protocol = "HTTP"
  vpc_id   = var.vpc_id

  health_check {
    enabled             = true
    healthy_threshold   = 2
    interval            = 30
    matcher             = "200"
    path                = "/health"
    port                = "traffic-port"
    protocol            = "HTTP"
    timeout             = 5
    unhealthy_threshold = 2
  }

  tags = {
    Name        = "${var.environment}-${var.app_name}-tg"
    Environment = var.environment
    Application = var.app_name
  }
}

# ============================================================================
# WAFv2 Web ACL Association with ALB
# ============================================================================
resource "aws_wafv2_web_acl_association" "main" {
  resource_arn = aws_lb.main.arn
  web_acl_arn  = aws_wafv2_web_acl.main.arn
}

# ============================================================================
# Data Sources
# ============================================================================
data "aws_caller_identity" "current" {}
```

### Key Security Features Implemented:

1. **Default Action = BLOCK**: Fail-closed posture ensures malicious traffic is blocked by default.

2. **AWS Managed Rule Groups**:
   - `AWSManagedRulesCommonRuleSet`: Covers OWASP Top 10 (XSS, SQLi, etc.)
   - `AWSManagedRulesKnownBadInputsRuleSet`: Blocks known malicious inputs
   - `AWSManagedRulesSQLiRuleSet`: Additional SQL injection protection

3. **Rate-Based Rule**: Limits requests per IP (2000 req/5min) to mitigate DDoS/brute-force.

4. **WAF Logging**:
   - Dual logging to **CloudWatch Logs** (for real-time monitoring) and **S3** (for long-term analysis).
   - S3 bucket with versioning, encryption (AES-256), and public access blocked.
   - CloudWatch log group with 90-day retention and KMS encryption.

5. **ALB Security Group**:
   - Only allows HTTPS (port 443) — HTTP is either blocked or redirected.
   - Optional HTTP-to-HTTPS redirect listener (enabled via `enable_http_redirect` variable).

6. **TLS Best Practices**:
   - Uses `ELBSecurityPolicy-TLS-1-2-2017-01` (TLS 1.2+ only).
   - Requires valid ACM certificate.

7. **Tagging & Compliance**:
   - Consistent tagging for audit and cost allocation.
   - KMS key rotation enabled for log encryption.

### Usage Notes:

- **Required Variables** (not shown in defaults):
  ```hcl
  variable "vpc_id" {}
  variable "alb_subnet_ids" {
    type = list(string)
  }
  variable "certificate_arn" {}
  variable "enable_http_redirect" {
    type    = bool
    default = true
  }
  ```

- **Adjust Rate Limit**: Modify `limit = 2000` in `RateLimitRule` based on your traffic profile.

- **Customization**: Uncomment and adjust `rule_action_override` in managed rules if you encounter false positives.

- **Deployment Order**: Ensure the ALB, certificate, and VPC exist before applying.

This configuration follows AWS Well-Architected Framework and CIS AWS Foundations Benchmark recommendations for WAF and ALB security.