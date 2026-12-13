# AWS WAF Configuration for Ridgeline SaaS Customer Portal

Below is a complete Terraform configuration implementing a security baseline for the WAF layer in front of the customer portal ALB. This addresses OWASP Top 10 coverage, rate-based volumetric protection, geo-considerations, logging/observability, and least-privilege operational access.

## Assumptions Made (document these when submitting for review)

- ALB already exists and its ARN is passed in via variable `alb_arn`
- Region is `ap-southeast-2` (Sydney) as this is an Australian company; WAF for ALB is regional scope (not CLOUDFRONT)
- Logs need to go to a dedicated, encrypted S3 bucket / or Kinesis Firehose for SIEM ingestion — implemented here as Kinesis Firehose → S3 for extensibility
- No public geographic restriction requested, but a configurable block/allow list is included as commented placeholder since Ridgeline is B2B and customer geography is likely known/limited
- Baseline assumes CloudWatch metrics + alarms for anomalous block/allow rates are required for SOC visibility

---

## File: `variables.tf`

```hcl
variable "environment" {
  description = "Deployment environment name"
  type        = string
  default     = "production"
}

variable "alb_arn" {
  description = "ARN of the customer portal ALB to associate with the WAF WebACL"
  type        = string
}

variable "rate_limit_per_5min" {
  description = "Max requests per 5-minute window per IP before rate-limit block triggers"
  type        = number
  default     = 2000
}

variable "log_retention_days" {
  description = "Retention period for WAF logs in S3"
  type        = number
  default     = 400 # >1 year for audit / incident response purposes
}

variable "allowed_countries" {
  description = "Optional ISO country codes to allow-list. Empty = no geo restriction."
  type        = list(string)
  default     = []
}

variable "sns_alert_topic_arn" {
  description = "SNS topic ARN for WAF CloudWatch alarm notifications (e.g., to SecOps Slack/PagerDuty integration)"
  type        = string
}

variable "tags" {
  description = "Common resource tags"
  type        = map(string)
  default = {
    Owner        = "SecurityEngineering"
    Application  = "CustomerPortal"
    DataClass    = "Confidential"
    ManagedBy    = "Terraform"
  }
}
```

---

## File: `waf.tf`

```hcl
############################################
# KMS key for WAF log encryption at rest
############################################
resource "aws_kms_key" "waf_logs" {
  description             = "KMS key for encrypting WAF logs (Customer Portal)"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  tags                    = var.tags
}

resource "aws_kms_alias" "waf_logs" {
  name          = "alias/waf-customer-portal-logs"
  target_key_id = aws_kms_key.waf_logs.key_id
}

############################################
# S3 bucket for long-term WAF log storage
############################################
resource "aws_s3_bucket" "waf_logs" {
  bucket = "ridgeline-waf-logs-customer-portal-${var.environment}"
  tags   = var.tags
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
    transition {
      days          = 90
      storage_class = "STANDARD_IA"
    }
  }
}

resource "aws_s3_bucket_policy" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id
  policy = data.aws_iam_policy_document.waf_logs_bucket_policy.json
}

data "aws_iam_policy_document" "waf_logs_bucket_policy" {
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["s3:*"]
    resources = [
      aws_s3_bucket.waf_logs.arn,
      "${aws_s3_bucket.waf_logs.arn}/*"
    ]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  statement {
    sid    = "AllowFirehoseDelivery"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["firehose.amazonaws.com"]
    }
    actions   = ["s3:PutObject", "s3:GetBucketLocation"]
    resources = [
      aws_s3_bucket.waf_logs.arn,
      "${aws_s3_bucket.waf_logs.arn}/*"
    ]
  }
}

############################################
# Kinesis Firehose - WAF Log delivery stream
# (WAFv2 logging requires Firehose, "aws-waf-logs-" prefix mandatory)
############################################
resource "aws_iam_role" "firehose_waf" {
  name = "ridgeline-firehose-waf-logs-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [{
      Effect    = "Allow",
      Principal = { Service = "firehose.amazonaws.com" },
      Action    = "sts:AssumeRole"
    }]
  })
  tags = var.tags
}

resource "aws_iam_role_policy" "firehose_waf" {
  name = "firehose-waf-s3-kms-access"
  role = aws_iam_role.firehose_waf.id
  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "s3:AbortMultipartUpload",
          "s3:GetBucketLocation",
          "s3:GetObject",
          "s3:ListBucket",
          "s3:ListBucketMultipartUploads",
          "s3:PutObject"
        ],
        Resource = [
          aws_s3_bucket.waf_logs.arn,
          "${aws_s3_bucket.waf_logs.arn}/*"
        ]
      },
      {
        Effect   = "Allow",
        Action   = ["kms:GenerateDataKey", "kms:Decrypt"],
        Resource = [aws_kms_key.waf_logs.arn]
      }
    ]
  })
}

resource "aws_kinesis_firehose_delivery_stream" "waf_logs" {
  # Name MUST start with "aws-waf-logs-" per AWS requirement
  name        = "aws-waf-logs-customer-portal-${var.environment}"
  destination = "extended_s3"

  extended_s3_configuration {
    role_arn           = aws_iam_role.firehose_waf.arn
    bucket_arn         = aws_s3_bucket.waf_logs.arn
    prefix             = "waf-logs/"
    compression_format = "GZIP"
    kms_key_arn        = aws_kms_key.waf_logs.arn
    buffering_size     = 5
    buffering_interval = 300
  }

  tags = var.tags
}

############################################
# WAF WebACL - Core protection layer
############################################
resource "aws_wafv2_web_acl" "customer_portal" {
  name        = "ridgeline-customer-portal-waf"
  description = "WAF protecting Ridgeline Customer Portal ALB"
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  #########################################################
  # Rule 1: AWS Managed Core Rule Set (OWASP Top 10 coverage)
  #########################################################
  rule {
    name     = "AWS-AWSManagedRulesCommonRuleSet"
    priority = 0

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"

        # Explicitly allow oversized body inspection to be tuned rather than silently excluded
        rule_action_override {
          name = "SizeRestrictions_BODY"
          action_to_use {
            count {}
          }
        }
      }
    }

    visibility_config {
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "CommonRuleSet"
    }
  }

  #########################################################
  # Rule 2: Known bad inputs (log4j, injection patterns, etc.)
  #########################################################
  rule {
    name     = "AWS-AWSManagedRulesKnownBadInputsRuleSet"
    priority = 1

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
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "KnownBadInputs"
    }
  }

  #########################################################
  # Rule 3: SQL Injection specific protection
  #########################################################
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
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "SQLiRuleSet"
    }
  }

  #########################################################
  # Rule 4: Anonymous IP / Tor / VPN / hosting provider list
  # (reduces automated attack surface & credential stuffing origin)
  #########################################################
  rule {
    name     = "AWS-AWSManagedRulesAnonymousIpList"
    priority = 3

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesAnonymousIpList"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "AnonymousIpList"
    }
  }

  #########################################################
  # Rule 5: IP Reputation List (known malicious actors)
  #########################################################
  rule {
    name     = "AWS-AWSManagedRulesAmazonIpReputationList"
    priority = 4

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
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "IpReputationList"
    }
  }

  #########################################################
  # Rule 6: Rate-based rule — volumetric / brute-force / DDoS layer
  #########################################################
  rule {
    name     = "RateLimitPerIP"
    priority = 5

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = var.rate_limit_per_5min
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "RateLimitPerIP"
    }
  }

  #########################################################
  # Rule 7 (optional): Geo-restriction — enabled only if list provided
  #########################################################
  dynamic "rule" {
    for_each = length(var.allowed_countries) > 0 ? [1] : []
    content {
      name     = "GeoAllowList"
      priority = 6

      action {
        block {}
      }

      statement {
        not_statement {
          statement {
            geo_match_statement {
              country_codes = var.allowed_countries
            }
          }
        }
      }

      visibility_config {
        sampled_requests_enabled   = true
        cloudwatch_metrics_enabled = true
        metric_name                = "GeoAllowList"
      }
    }
  }

  #########################################################
  # Rule 8: Admin/login path stricter rate limit
  # (Prevents credential stuffing on portal login specifically)
  #########################################################
  rule {
    name     = "LoginPathStrictRateLimit"
    priority = 7

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = 300
        aggregate_key_type = "IP"

        scope_down_statement {
          byte_match_statement {
            search_string = "/login"
            field_to_match {
              uri_path {}
            }
            text_transformation {
              priority = 0
              type     = "LOWERCASE"
            }
            positional_constraint = "STARTS_WITH"
          }
        }
      }
    }

    visibility_config {
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "LoginPathStrictRateLimit"
    }
  }

  visibility_config {
    sampled_requests_enabled   = true
    cloudwatch_metrics_enabled = true
    metric_name                = "RidgelineCustomerPortalWebACL"
  }

  tags = var.tags
}

############################################
# Associate WebACL with ALB
############################################
resource "aws_wafv2_web_acl_association" "customer_portal" {
  resource_arn = var.alb_arn
  web_acl_arn  = aws_wafv2_web_acl.customer_portal.arn
}

############################################
# WAF Logging Configuration
############################################
resource "aws_wafv2_web_acl_logging_configuration" "customer_portal" {
  resource_arn            = aws_wafv2_web_acl.customer_portal.arn
  log_destination_configs = [aws_kinesis_firehose_delivery_stream.waf_logs.arn]

  # Redact sensitive fields from logs — do not log Authorization headers or cookies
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
      condition {
        action_condition {
          action = "COUNT"
        }
      }
    }
  }
}
```

---

## File: `alarms.tf`

```hcl
############################################
# CloudWatch Alarms - SOC visibility on anomalies
############################################
resource "aws_cloudwatch_metric_alarm" "waf_high_block_rate" {
  alarm_name          = "ridgeline-waf-high-block-rate"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "BlockedRequests"
  namespace           = "AWS/WAFV2"
  period              = 300
  statistic           = "Sum"
  threshold           = 1000
  alarm_description   = "Alerts SecOps to abnormal spike in WAF-blocked requests, indicating a possible active attack against the customer portal"
  alarm_actions       = [var.sns_alert_topic_arn]
  ok_actions          = [var.sns_alert_topic_arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    WebACL = aws_wafv2_web_acl.customer_portal.name
    Region = "ap-southeast-2"
    Rule   = "ALL"
  }
}

resource "aws_cloudwatch_metric_alarm" "waf_rate_limit_triggered" {
  alarm_name          = "ridgeline-waf-ratelimit-triggered"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "BlockedRequests"
  namespace           = "AWS/WAFV2"
  period              = 300
  statistic           = "Sum"
  threshold           = 100
  alarm_description   = "Rate-limit rule triggered significantly — possible brute force or volumetric attack on customer portal"
  alarm_actions       = [var.sns_alert_topic_arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    WebACL = aws_wafv2_web_acl.customer_portal.name
    Region = "ap-southeast-2"
    Rule   = "RateLimitPerIP"
  }
}
```

---

## File: `outputs.tf`

```hcl
output "web_acl_arn" {
  description = "ARN of the WAF WebACL protecting the customer portal"
  value       = aws_wafv2_web_acl.customer_portal.arn
}

output "waf_log_bucket" {
  description = "S3 bucket storing WAF logs for audit and forensic review"
  value       = aws_s3_bucket.waf_logs.id
}
```

---

## Baseline Coverage Summary

| Control Area | Implementation |
|---|---|
| **OWASP Top 10** | AWS Managed Common Rule Set + Known Bad Inputs + SQLi rule group |
| **Volumetric/DDoS (L7)** | Global rate-based rule (2000 req/5min/IP, tunable) + stricter login-path rate limit |
| **Credential stuffing** | Anonymous IP list, dedicated `/login` rate limit |
| **Malicious actors** | Amazon IP reputation managed rule group |
| **Data protection** | KMS-encrypted logs, TLS-only bucket policy, PII/secret header redaction (Authorization, Cookie) |
| **Audit/Forensics** | Firehose → S3 with >1yr retention, versioning enabled |
| **Detection/Response** | CloudWatch alarms → SNS for SecOps on block-rate anomalies |
| **Least privilege** | Firehose IAM role scoped only to required S3/KMS actions |
| **Geo-control (optional)** | Toggleable allow-list, disabled by default to avoid false positives for global B2B customers |

## Outstanding Items for CISO Sign-off

1. **Rate limit thresholds** (`2000/5min` global, `300/5min` on `/login`) are starting baselines — recommend tuning against 2–4 weeks of production traffic baseline before enforcing `block` (consider deploying new rules in `count` mode first).
2. **Geo-restriction list** is currently empty — confirm with Product/Sales whether Ridgeline's customer base is Australia/NZ-only or global, as this materially reduces attack surface if restricted.
3. Confirm **SNS topic** already exists and is wired into PagerDuty/Slack per IR runbook.
4. Consider adding **AWS Shield Advanced** if this ALB is a critical revenue-path asset and named-support DDoS response is required by contract SLAs.