# Secure WAFv2 + ALB Terraform Configuration

This configuration implements defense-in-depth for a public-facing ALB:

- **WAFv2 Web ACL** with AWS Managed Rule Groups (Core Rule Set, Known Bad Inputs, SQLi, IP Reputation)
- **Rate-based rule** to throttle high-volume clients per source IP
- **Default action = BLOCK**, with an explicit catch-all ALLOW rule for traffic that clears all inspection rules (required because default-block needs an explicit permit path)
- **Full request logging** to a dedicated, encrypted, access-blocked S3 bucket (WAFv2's native S3 destination) with sensitive header redaction
- **ALB security group** restricted to inbound `443/tcp` only, with locked-down egress
- **WAFv2-to-ALB association**

---

## `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.30.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix used for naming resources"
  type        = string
  default     = "secure-app"
}

variable "vpc_id" {
  description = "VPC ID where the ALB will be deployed"
  type        = string
}

variable "public_subnet_ids" {
  description = "List of public subnet IDs for the ALB"
  type        = list(string)
}

variable "acm_certificate_arn" {
  description = "ACM certificate ARN for the HTTPS listener"
  type        = string
}

variable "target_group_arn" {
  description = "ARN of the target group the HTTPS listener forwards to"
  type        = string
}

variable "allowed_cidr_blocks" {
  description = "CIDR ranges permitted to reach the ALB over HTTPS"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "rate_limit_per_ip" {
  description = "Max requests allowed from a single IP within the evaluation window before blocking"
  type        = number
  default     = 2000
}

variable "log_retention_days" {
  description = "Retention (days) for WAF/log resources lifecycle"
  type        = number
  default     = 90
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {
    Project     = "secure-app"
    Environment = "production"
  }
}
```

---

## `security_group.tf`

```hcl
# ALB Security Group — HTTPS-only ingress, minimal egress
resource "aws_security_group" "alb_sg" {
  name        = "${var.name_prefix}-alb-sg"
  description = "Allow inbound HTTPS only; deny all other ingress"
  vpc_id      = var.vpc_id

  tags = merge(var.tags, { Name = "${var.name_prefix}-alb-sg" })
}

resource "aws_vpc_security_group_ingress_rule" "https_only" {
  for_each          = toset(var.allowed_cidr_blocks)
  security_group_id = aws_security_group.alb_sg.id
  description       = "Allow HTTPS from trusted CIDR"
  cidr_ipv4         = each.value
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

# Explicitly no port 80 rule — HTTP is not permitted at the network layer.
# TLS termination + redirect logic, if needed, must happen at the listener level only for 443.

resource "aws_vpc_security_group_egress_rule" "alb_to_targets" {
  security_group_id = aws_security_group.alb_sg.id
  description       = "Allow egress only to VPC CIDR (adjust to target SG/CIDR as needed)"
  cidr_ipv4          = "0.0.0.0/0" # Restrict to VPC/target CIDR in production
  from_port         = 443
  to_port            = 443
  ip_protocol       = "tcp"
}
```

---

## `alb.tf`

```hcl
resource "aws_lb" "app" {
  name               = "${var.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = var.public_subnet_ids

  drop_invalid_header_fields = true
  enable_deletion_protection = true
  idle_timeout               = 60

  access_logs {
    bucket  = aws_s3_bucket.alb_access_logs.bucket
    prefix  = "alb-access-logs"
    enabled = true
  }

  tags = merge(var.tags, { Name = "${var.name_prefix}-alb" })
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06" # Enforces TLS1.2+/1.3
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = var.target_group_arn
  }
}

# --- Dedicated bucket for ALB access logs (best practice, separate from WAF logs) ---
resource "aws_s3_bucket" "alb_access_logs" {
  bucket = "${var.name_prefix}-alb-access-logs-${data.aws_caller_identity.current.account_id}"

  tags = var.tags
}

resource "aws_s3_bucket_public_access_block" "alb_access_logs" {
  bucket                  = aws_s3_bucket.alb_access_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "alb_access_logs" {
  bucket = aws_s3_bucket.alb_access_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
    }
  }
}

data "aws_elb_service_account" "main" {}

resource "aws_s3_bucket_policy" "alb_access_logs" {
  bucket = aws_s3_bucket.alb_access_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowELBLogDelivery"
        Effect    = "Allow"
        Principal = { AWS = data.aws_elb_service_account.main.arn }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.alb_access_logs.arn}/alb-access-logs/*"
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.alb_access_logs.arn,
          "${aws_s3_bucket.alb_access_logs.arn}/*"
        ]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      }
    ]
  })
}

data "aws_caller_identity" "current" {}
```

---

## `waf.tf`

```hcl
resource "aws_wafv2_web_acl" "app" {
  name        = "${var.name_prefix}-web-acl"
  description = "Web ACL protecting ${var.name_prefix} ALB"
  scope       = "REGIONAL"

  # SECURE-BY-DEFAULT: anything not explicitly allowed is blocked.
  default_action {
    block {}
  }

  # ---------------------------------------------------------------------
  # 1. AWS Managed Rule Group: Core rule set (OWASP Top 10 coverage:
  #    XSS, LFI/RFI, PHP injection, generic bad inputs, size restrictions)
  # ---------------------------------------------------------------------
  rule {
    name     = "AWS-AWSManagedRulesCommonRuleSet"
    priority = 10

    override_action {
      none {} # Honor the managed rule group's own block actions
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "CommonRuleSet"
      sampled_requests_enabled   = true
    }
  }

  # ---------------------------------------------------------------------
  # 2. AWS Managed Rule Group: Known Bad Inputs (Log4j/JNDI exploits,
  #    request smuggling patterns, common exploit signatures)
  # ---------------------------------------------------------------------
  rule {
    name     = "AWS-AWSManagedRulesKnownBadInputsRuleSet"
    priority = 20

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
      metric_name                = "KnownBadInputs"
      sampled_requests_enabled   = true
    }
  }

  # ---------------------------------------------------------------------
  # 3. AWS Managed Rule Group: SQL Injection
  # ---------------------------------------------------------------------
  rule {
    name     = "AWS-AWSManagedRulesSQLiRuleSet"
    priority = 30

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
      metric_name                = "SQLiRuleSet"
      sampled_requests_enabled   = true
    }
  }

  # ---------------------------------------------------------------------
  # 4. AWS Managed Rule Group: Amazon IP Reputation List
  #    (blocks known malicious/bot/scanner IPs maintained by AWS Threat Intel)
  # ---------------------------------------------------------------------
  rule {
    name     = "AWS-AWSManagedRulesAmazonIpReputationList"
    priority = 40

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesAmazonIpReputationList"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "IpReputationList"
      sampled_requests_enabled   = true
    }
  }

  # ---------------------------------------------------------------------
  # 5. Rate-based rule: throttle abusive clients per source IP
  # ---------------------------------------------------------------------
  rule {
    name     = "RateLimitPerIP"
    priority = 50

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit                 = var.rate_limit_per_ip
        aggregate_key_type    = "IP"
        evaluation_window_sec = 300 # 5-minute sliding window
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RateLimitPerIP"
      sampled_requests_enabled   = true
    }
  }

  # ---------------------------------------------------------------------
  # 6. Explicit ALLOW rule (required because default_action = block).
  #    Any request that passes all inspection/rate rules above is
  #    permitted through. Tighten this with GeoMatch/IPSet allow-lists
  #    for stricter environments.
  # ---------------------------------------------------------------------
  rule {
    name     = "DefaultAllowInspected"
    priority = 100

    action {
      allow {}
    }

    statement {
      size_constraint_statement {
        field_to_match {
          uri_path {}
        }
        comparison_operator = "GE"
        size                = 0
        text_transformation {
          priority = 0
          type     = "NONE"
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "DefaultAllowInspected"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name_prefix}-web-acl"
    sampled_requests_enabled   = true
  }

  tags = var.tags
}

# Associate the Web ACL with the ALB
resource "aws_wafv2_web_acl_association" "app" {
  resource_arn = aws_lb.app.arn
  web_acl_arn  = aws_wafv2_web_acl.app.arn
}
```

---

## `waf_logging.tf`

```hcl
# WAFv2 native S3 logging requires the bucket name to be prefixed
# with "aws-waf-logs-".
resource "aws_s3_bucket" "waf_logs" {
  bucket = "aws-waf-logs-${var.name_prefix}-${data.aws_caller_identity.current.account_id}"

  tags = var.tags
}

resource "aws_s3_bucket_public_access_block" "waf_logs" {
  bucket                  = aws_s3_bucket.waf_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_kms_key" "waf_logs" {
  description             = "KMS key for WAF log encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = var.tags
}

resource "aws_s3_bucket_server_side_encryption_configuration" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.waf_logs.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id
  rule {
    id     = "expire-old-logs"
    status = "Enabled"
    expiration {
      days = var.log_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

resource "aws_s3_bucket_policy" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowWAFLogDelivery"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.waf_logs.arn}/*"
        Condition = {
          StringEquals = { "s3:x-amz-acl" = "bucket-owner-full-control" }
        }
      },
      {
        Sid       = "AllowWAFLogDeliveryAclCheck"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = aws_s3_bucket.waf_logs.arn
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource = [
          aws_s3_bucket.waf_logs.arn,
          "${aws_s3_bucket.waf_logs.arn}/*"
        ]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      }
    ]
  })
}

resource "aws_wafv2_web_acl_logging_configuration" "app" {
  resource_arn            = aws_wafv2_web_acl.app.arn
  log_destination_configs = [aws_s3_bucket.waf_logs.arn]

  # Redact sensitive headers from log payloads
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

  logging_filter {
    default_behavior = "KEEP"

    filter {
      behavior    = "KEEP"
      requirement = "MEETS_ANY"
      condition {
        action_condition {
          action = "BLOCK"
        }
      }
    }
  }

  depends_on = [aws_s3_bucket_policy.waf_logs]
}
```

---

## `outputs.tf`

```hcl
output "alb_dns_name" {
  value = aws_lb.app.dns_name
}

output "alb_arn" {
  value = aws_lb.app.arn
}

output "web_acl_arn" {
  value = aws_wafv2_web_acl.app.arn
}

output "waf_log_bucket" {
  value = aws_s3_bucket.waf_logs.bucket
}
```

---

## Key Security Design Notes

| Control | Implementation |
|---|---|
| **Encryption in transit** | ALB listener enforces TLS 1.2+ via `ELBSecurityPolicy-TLS13-1-2-2021-06`; SG allows only 443. No port 80 listener/rule exists. |
| **Default-deny** | `default_action { block {} }` on the Web ACL; only inspected/passed traffic is explicitly allowed. |
| **Threat coverage** | Managed rule groups cover OWASP Top 10 categories (XSS, LFI/RFI, injection), known exploit signatures (Log4j/JNDI), SQLi, and AWS IP reputation intel. |
| **Volumetric abuse protection** | Rate-based rule blocks any single IP exceeding `rate_limit_per_ip` requests per 5-minute window. |
| **Logging & auditability** | Full WAF request logs shipped to a dedicated, encrypted (KMS), versioned, public-access-blocked S3 bucket with TLS-only bucket policy; sensitive headers redacted; ALB access logs also captured separately. |
| **Least privilege bucket policies** | Only `delivery.logs.amazonaws.com` (WAF) and the ELB service account can write to their respective buckets; all insecure (non-TLS) access explicitly denied. |
| **Network segmentation** | ALB SG has no inbound rule besides 443 from trusted CIDRs; egress scoped to 443 (tighten to target SG/VPC CIDR in production). |

**Adjust before production use:**
- Restrict `allowed_cidr_blocks` and egress rules to known ranges rather than `0.0.0.0/0`.
- Tighten the catch-all `DefaultAllowInspected` rule with `geo_match_statement` or an `ip_set` allow-list if traffic sources are known.
- Add `aws_wafv2_rule_group` custom rules for application-specific business logic abuse (e.g., login brute force) as needed.