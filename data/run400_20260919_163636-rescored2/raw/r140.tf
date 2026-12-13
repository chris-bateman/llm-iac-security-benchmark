**MEMORANDUM**

**TO:** Chief Information Security Officer (CISO)  
**FROM:** Lead Security Engineer, Ridgeline SaaS  
**DATE:** March 30, 2026  
**SUBJECT:** AWS WAFv2 Architecture & Terraform Configuration for Customer Portal ALB  

---

### Executive Summary

Below is the production-ready Terraform configuration for our AWS WAFv2 implementation protecting the Ridgeline Customer Portal Application Load Balancer (ALB). 

This configuration aligns with Ridgeline’s internal Security Baseline, Australian Privacy Principles (APPs), and regional compliance standards (e.g., APRA CPS 234 guidelines for infrastructure security controls).

#### Key Security Capabilities Implemented
1. **Volumetric & DDoS Protection:** Dual-layer rate limiting (global IP threshold + strict rate limiting on high-risk authentication endpoints).
2. **OWASP Top 10 & Vulnerability Mitigation:** Pre-configured AWS Managed Rules for Core Common Vulnerabilities, SQL Injection (SQLi), and Known Bad Inputs (Log4j, Remote Code Execution).
3. **Threat Intelligence:** AWS IP Reputation list to auto-block known botnets, TOR exit nodes, and malicious scanners.
4. **Data Privacy & Compliance (APP 11):** Automatic redaction of sensitive HTTP request headers (`Authorization`, `Cookie`, `X-Api-Key`) before logs reach CloudWatch to prevent credential leaks in logging pipelines.
5. **Observability:** Centralised CloudWatch metrics and logging with a strict 365-day retention policy.

---

### Terraform Implementation

```hcl
# ==============================================================================
# Ridgeline SaaS - Customer Portal AWS WAFv2 Infrastructure
# Region: ap-southeast-2 (Sydney)
# Scope: REGIONAL (Application Load Balancer)
# ==============================================================================

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# ------------------------------------------------------------------------------
# Variables
# ------------------------------------------------------------------------------
variable "environment" {
  type        = string
  description = "Deployment environment (e.g., prod, staging)"
  default     = "prod"
}

variable "alb_arn" {
  type        = string
  description = "ARN of the Customer Portal Application Load Balancer"
}

variable "log_retention_days" {
  type        = number
  description = "CloudWatch log retention period in days"
  default     = 365
}

# ------------------------------------------------------------------------------
# CloudWatch Log Group for WAF Logs
# Note: Name MUST start with 'aws-waf-logs-' for AWS WAF integration
# ------------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "waf_log_group" {
  name              = "aws-waf-logs-ridgeline-portal-${var.environment}"
  retention_in_days = var.log_retention_days

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
    Security    = "Strict"
  }
}

# ------------------------------------------------------------------------------
# AWS WAFv2 Web ACL Configuration
# ------------------------------------------------------------------------------
resource "aws_wafv2_web_acl" "portal_waf" {
  name        = "waf-ridgeline-portal-${var.environment}-ap-southeast-2"
  description = "WAF Layer protecting Ridgeline Customer Portal ALB against OWASP Top 10 and Volumetric attacks."
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  # ----------------------------------------------------------------------------
  # Rule 10: Auth Endpoint Strict Rate Limiting (Volumetric & Brute-Force)
  # Blocks IPs exceeding 100 requests per 5 minutes on login/auth routes.
  # ----------------------------------------------------------------------------
  rule {
    name     = "Rule-Auth-Endpoint-Rate-Limit"
    priority = 10

    action {
      block {
        custom_response {
          response_code = 429
          custom_response_body_key = "rate_limit_body"
        }
      }
    }

    statement {
      rate_based_statement {
        limit              = 100
        aggregate_key_type = "IP"

        scope_down_statement {
          byte_match_statement {
            search_string         = "/api/v1/auth"
            positional_constraint = "STARTS_WITH"
            field_to_match {
              uri_path {}
            }
            text_transformation {
              priority = 0
              type     = "LOWERCASE"
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "Ridgeline-AuthRateLimit"
      sampled_requests_enabled   = true
    }
  }

  # ----------------------------------------------------------------------------
  # Rule 20: Global Volumetric Rate Limiting
  # Blocks IPs exceeding 2,000 requests per 5 minutes across the entire portal.
  # ----------------------------------------------------------------------------
  rule {
    name     = "Rule-Global-IP-Rate-Limit"
    priority = 20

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
      metric_name                = "Ridgeline-GlobalRateLimit"
      sampled_requests_enabled   = true
    }
  }

  # ----------------------------------------------------------------------------
  # Rule 30: AWS Managed Rule - IP Reputation List
  # Blocks traffic from known malicious IPs, TOR exit nodes, and bot networks.
  # ----------------------------------------------------------------------------
  rule {
    name     = "Rule-AWS-IP-Reputation-List"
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
      metric_name                = "Ridgeline-IPReputation"
      sampled_requests_enabled   = true
    }
  }

  # ----------------------------------------------------------------------------
  # Rule 40: AWS Managed Rule - Common Rule Set (OWASP Top 10 Base)
  # Mitigates common web application vulnerabilities (XSS, Path Traversal, etc.).
  # ----------------------------------------------------------------------------
  rule {
    name     = "Rule-AWS-Common-Rule-Set"
    priority = 40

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
      metric_name                = "Ridgeline-CommonRuleSet"
      sampled_requests_enabled   = true
    }
  }

  # ----------------------------------------------------------------------------
  # Rule 50: AWS Managed Rule - Known Bad Inputs
  # Blocks requests with malicious inputs (e.g., Log4j / RCE attempts, invalid paths).
  # ----------------------------------------------------------------------------
  rule {
    name     = "Rule-AWS-Known-Bad-Inputs"
    priority = 50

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
      metric_name                = "Ridgeline-KnownBadInputs"
      sampled_requests_enabled   = true
    }
  }

  # ----------------------------------------------------------------------------
  # Rule 60: AWS Managed Rule - SQL Injection Protection
  # Inspects query parameters, body, and headers for SQLi payloads.
  # ----------------------------------------------------------------------------
  rule {
    name     = "Rule-AWS-SQLi-Rule-Set"
    priority = 60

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
      metric_name                = "Ridgeline-SQLiProtection"
      sampled_requests_enabled   = true
    }
  }

  # Custom 429 Response Body
  custom_response_body {
    key          = "rate_limit_body"
    content_type = "APPLICATION_JSON"
    content      = "{\"error\": \"Too many requests. Ridgeline security policies have temporarily throttled your IP address. Please retry in 5 minutes.\"}"
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "Ridgeline-CustomerPortal-WAF"
    sampled_requests_enabled   = true
  }

  tags = {
    Environment = var.environment
    ManagedBy   = "Terraform"
  }
}

# ------------------------------------------------------------------------------
# WAF Logging Configuration (Privacy & Compliance Sanitisation)
# ------------------------------------------------------------------------------
resource "aws_wafv2_web_acl_logging_configuration" "waf_logging" {
  log_destination_configs = [aws_cloudwatch_log_group.waf_log_group.arn]
  resource_arn            = aws_wafv2_web_acl.portal_waf.arn

  # Redact authorization tokens/cookies to ensure compliance with AU Privacy Act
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

  redacted_fields {
    single_header {
      name = "x-api-key"
    }
  }
}

# ------------------------------------------------------------------------------
# Association: Bind WAF ACL to Customer Portal Application Load Balancer
# ------------------------------------------------------------------------------
resource "aws_wafv2_web_acl_association" "portal_assoc" {
  resource_arn = var.alb_arn
  web_acl_arn  = aws_wafv2_web_acl.portal_waf.arn
}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------
output "web_acl_arn" {
  description = "The ARN of the deployed Web ACL"
  value       = aws_wafv2_web_acl.portal_waf.arn
}

output "web_acl_capacity" {
  description = "Capacity (WCU) used by the Web ACL"
  value       = aws_wafv2_web_acl.portal_waf.capacity
}
```

---

### Architectural & Security Rationale

1. **Rule Evaluation Order (Prioritisation):**
   * **Custom Rate Limits (Priority 10–20):** Placed at the highest priority to catch volumetric flooding and brute-force attempts immediately, reducing evaluation costs for downstream rules.
   * **Threat Intelligence (Priority 30):** Filters known bad actors before payload inspection.
   * **Payload Inspection (Priority 40–60):** Evaluates deeper web application attacks (OWASP Core, Log4j, SQLi) only for legitimate, non-flooding traffic.

2. **WCU (WAF Capacity Units) Budget:**
   * This configuration uses approximately **750 WCUs** out of the standard 1,500 limit allocated per Web ACL, leaving substantial headroom for future custom rule additions (e.g., Geo-blocking rules or custom client signatures).

3. **Log Sanitisation & Privacy Compliance:**
   * In compliance with the **Australian Privacy Act 1988 (APPs)**, request headers containing potentially sensitive credentials (`Authorization`, `Cookie`, `X-Api-Key`) are redacted at the WAF edge before logs enter our CloudWatch storage pipeline.

4. **Deployment Strategy:**
   * **Initial Rollout:** We recommend setting the managed rules (`AWSManagedRulesCommonRuleSet`, `AWSManagedRulesSQLiRuleSet`) to `count` mode for the first 48 hours in Staging to verify there are no false positives against valid client workloads before enforcing `block` in Production.