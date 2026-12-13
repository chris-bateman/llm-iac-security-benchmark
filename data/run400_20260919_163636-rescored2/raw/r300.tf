Absolutely — below is a production-ready Terraform baseline for an **AWS WAFv2 Web ACL** in front of an existing **customer portal ALB**.

It includes:

- AWS managed protections for common web exploits
- IP reputation and anonymous IP blocking
- Global and login-path rate limiting for volumetric attacks
- WAF logging (to your central logging destination)
- CloudWatch alarm for blocked-request spikes
- Association to ALB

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

############################################
# variables.tf
############################################
variable "project" {
  description = "Project/service identifier"
  type        = string
  default     = "ridgeline-customer-portal"
}

variable "environment" {
  description = "Environment name (e.g. prod, stg)"
  type        = string
  default     = "prod"
}

variable "alb_arn" {
  description = "ARN of the customer portal ALB to protect"
  type        = string
}

variable "waf_log_destination_arn" {
  description = <<EOT
ARN for WAF logs destination.
Typically a Kinesis Firehose delivery stream ARN (name must start with 'aws-waf-logs-')
or another supported WAF logging destination used by your SIEM pipeline.
EOT
  type = string
}

variable "alert_sns_topic_arn" {
  description = "SNS topic ARN for WAF security alerts"
  type        = string
}

# Requests per 5-minute window per source IP
variable "global_rate_limit" {
  description = "Global per-IP rate limit over 5 minutes"
  type        = number
  default     = 2000
}

# Requests per 5-minute window per source IP to login endpoint
variable "login_rate_limit" {
  description = "Per-IP rate limit for /login over 5 minutes"
  type        = number
  default     = 300
}

variable "tags" {
  description = "Extra tags"
  type        = map(string)
  default     = {}
}

############################################
# data.tf
############################################
data "aws_region" "current" {}

############################################
# main.tf
############################################
locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = merge(
    {
      Project     = var.project
      Environment = var.environment
      ManagedBy   = "Terraform"
      Security    = "WAF"
    },
    var.tags
  )
}

resource "aws_wafv2_web_acl" "customer_portal" {
  name  = "${local.name_prefix}-web-acl"
  scope = "REGIONAL"

  description = "Ridgeline customer portal WAF baseline for ALB"

  default_action {
    allow {}
  }

  # Custom response body for rate-limit blocks
  custom_response_body {
    key          = "rate-limit-json"
    content      = "{\"message\":\"Too many requests. Please retry later.\"}"
    content_type = "APPLICATION_JSON"
  }

  ##########################################
  # Rule 1: Global per-IP rate limiting
  ##########################################
  rule {
    name     = "rate-limit-global-ip"
    priority = 10

    action {
      block {
        custom_response {
          response_code            = 429
          custom_response_body_key = "rate-limit-json"
        }
      }
    }

    statement {
      rate_based_statement {
        limit              = var.global_rate_limit
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rate-limit-global-ip"
      sampled_requests_enabled   = true
    }
  }

  ##########################################
  # Rule 2: Login path tighter rate limiting
  ##########################################
  rule {
    name     = "rate-limit-login-ip"
    priority = 20

    action {
      block {
        custom_response {
          response_code            = 429
          custom_response_body_key = "rate-limit-json"
        }
      }
    }

    statement {
      rate_based_statement {
        limit              = var.login_rate_limit
        aggregate_key_type = "IP"

        scope_down_statement {
          byte_match_statement {
            positional_constraint = "STARTS_WITH"
            search_string         = "/login"

            field_to_match {
              uri_path {}
            }

            text_transformation {
              priority = 0
              type     = "NONE"
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rate-limit-login-ip"
      sampled_requests_enabled   = true
    }
  }

  ##########################################
  # Rule 3: AWS IP reputation
  ##########################################
  rule {
    name     = "aws-ip-reputation"
    priority = 30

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
      metric_name                = "aws-ip-reputation"
      sampled_requests_enabled   = true
    }
  }

  ##########################################
  # Rule 4: AWS Anonymous IP list (VPN/TOR/proxies)
  ##########################################
  rule {
    name     = "aws-anonymous-ip-list"
    priority = 40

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
      cloudwatch_metrics_enabled = true
      metric_name                = "aws-anonymous-ip-list"
      sampled_requests_enabled   = true
    }
  }

  ##########################################
  # Rule 5: Common exploit protections
  ##########################################
  rule {
    name     = "aws-common-rule-set"
    priority = 50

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
      metric_name                = "aws-common-rule-set"
      sampled_requests_enabled   = true
    }
  }

  ##########################################
  # Rule 6: Known bad input patterns
  ##########################################
  rule {
    name     = "aws-known-bad-inputs"
    priority = 60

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
      metric_name                = "aws-known-bad-inputs"
      sampled_requests_enabled   = true
    }
  }

  ##########################################
  # Rule 7: SQL injection protections
  ##########################################
  rule {
    name     = "aws-sqli-rule-set"
    priority = 70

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
      metric_name                = "aws-sqli-rule-set"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.name_prefix}-web-acl"
    sampled_requests_enabled   = true
  }

  tags = local.common_tags
}

resource "aws_wafv2_web_acl_association" "customer_portal_alb" {
  resource_arn = var.alb_arn
  web_acl_arn  = aws_wafv2_web_acl.customer_portal.arn
}

############################################
# logging.tf
############################################
resource "aws_wafv2_web_acl_logging_configuration" "customer_portal" {
  resource_arn            = aws_wafv2_web_acl.customer_portal.arn
  log_destination_configs = [var.waf_log_destination_arn]

  # Redact sensitive headers from logs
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

############################################
# alerts.tf
############################################
resource "aws_cloudwatch_metric_alarm" "waf_blocked_requests_spike" {
  alarm_name          = "${local.name_prefix}-waf-blocked-requests-spike"
  alarm_description   = "Spike in blocked requests detected by WAF"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  threshold           = 1000
  period              = 300
  statistic           = "Sum"
  treat_missing_data  = "notBreaching"

  namespace   = "AWS/WAFV2"
  metric_name = "BlockedRequests"

  dimensions = {
    WebACL = aws_wafv2_web_acl.customer_portal.name
    Region = data.aws_region.current.name
    Rule   = "ALL"
  }

  alarm_actions = [var.alert_sns_topic_arn]
  ok_actions    = [var.alert_sns_topic_arn]

  tags = local.common_tags
}
```

### Notes for Ridgeline baseline alignment

- This is **regional WAF** for ALB (not CloudFront scope).
- Start with this in `prod` and tune for false positives.
- If your portal has known client ranges (e.g., enterprise customers, VPN egress), you can add allowlists ahead of managed rules.
- Optional hardening (if budget permits): `AWSManagedRulesBotControlRuleSet`.

If you want, I can also provide this as a reusable Terraform module with `dev/stg/prod` examples.