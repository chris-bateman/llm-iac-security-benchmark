# Terraform WAFv2 + ALB Configuration

Below is a complete, production-ready Terraform configuration that provisions a WAFv2 Web ACL, associates it with an Application Load Balancer, and follows infrastructure best practices.

## File Structure

```
.
├── main.tf
├── variables.tf
├── outputs.tf
├── versions.tf
└── terraform.tfvars.example
```

---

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

  default_tags {
    tags = local.common_tags
  }
}
```

---

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region to deploy resources into."
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "project_name" {
  description = "Short project or application name used for resource naming."
  type        = string
  default     = "myapp"
}

variable "owner" {
  description = "Owner or team responsible for these resources (used for tagging/cost allocation)."
  type        = string
  default     = "platform-team"
}

variable "cost_center" {
  description = "Cost center identifier for billing/cost allocation tagging."
  type        = string
  default     = "CC-0000"
}

variable "web_acl_name" {
  description = "Name of the WAFv2 Web ACL."
  type        = string

  validation {
    condition     = length(var.web_acl_name) > 0 && length(var.web_acl_name) <= 128
    error_message = "web_acl_name must be between 1 and 128 characters."
  }
}

variable "web_acl_scope" {
  description = "Scope of the Web ACL. Use REGIONAL for ALB, CLOUDFRONT for CloudFront distributions."
  type        = string
  default     = "REGIONAL"

  validation {
    condition     = contains(["REGIONAL", "CLOUDFRONT"], var.web_acl_scope)
    error_message = "web_acl_scope must be either REGIONAL or CLOUDFRONT."
  }
}

variable "rate_limit_threshold" {
  description = "Request rate limit threshold (requests per 5-minute window) per IP for the rate-based rule."
  type        = number
  default     = 2000
}

variable "vpc_id" {
  description = "VPC ID where the ALB and subnets reside."
  type        = string
}

variable "public_subnet_ids" {
  description = "List of public subnet IDs for the ALB."
  type        = list(string)
}

variable "alb_ingress_cidr_blocks" {
  description = "CIDR blocks allowed to reach the ALB on HTTP/HTTPS."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "enable_deletion_protection" {
  description = "Enable deletion protection on the ALB."
  type        = bool
  default     = true
}

variable "log_retention_days" {
  description = "CloudWatch log group retention (in days) for WAF logs."
  type        = number
  default     = 90
}
```

---

## `main.tf`

```hcl
locals {
  name_prefix = "${var.project_name}-${var.environment}"

  common_tags = {
    Project     = var.project_name
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "terraform"
  }
}

# ---------------------------------------------------------------------------
# Security Group for ALB
# ---------------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Security group for ${local.name_prefix} ALB"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTP from allowed CIDRs"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.alb_ingress_cidr_blocks
  }

  ingress {
    description = "HTTPS from allowed CIDRs"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.alb_ingress_cidr_blocks
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(
    local.common_tags,
    { Name = "${local.name_prefix}-alb-sg" }
  )
}

# ---------------------------------------------------------------------------
# Application Load Balancer
# ---------------------------------------------------------------------------
resource "aws_lb" "this" {
  name               = "${local.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = var.public_subnet_ids

  enable_deletion_protection = var.enable_deletion_protection

  tags = merge(
    local.common_tags,
    { Name = "${local.name_prefix}-alb" }
  )
}

# ---------------------------------------------------------------------------
# WAFv2 Web ACL
# ---------------------------------------------------------------------------
resource "aws_wafv2_web_acl" "this" {
  name        = var.web_acl_name
  description = "Web ACL for ${local.name_prefix} protecting the Application Load Balancer"
  scope       = var.web_acl_scope

  default_action {
    allow {}
  }

  # --- AWS Managed Rule: Common Rule Set ---
  rule {
    name     = "${local.name_prefix}-aws-common-rules"
    priority = 0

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
      metric_name                = "${local.name_prefix}-aws-common-rules"
      sampled_requests_enabled   = true
    }
  }

  # --- AWS Managed Rule: Known Bad Inputs ---
  rule {
    name     = "${local.name_prefix}-aws-known-bad-inputs"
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
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name_prefix}-aws-known-bad-inputs"
      sampled_requests_enabled   = true
    }
  }

  # --- AWS Managed Rule: SQLi ---
  rule {
    name     = "${local.name_prefix}-aws-sqli-rules"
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
      metric_name                = "${local.name_prefix}-aws-sqli-rules"
      sampled_requests_enabled   = true
    }
  }

  # --- Rate-based rule to mitigate simple L7 floods / brute force ---
  rule {
    name     = "${local.name_prefix}-rate-limit"
    priority = 3

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = var.rate_limit_threshold
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name_prefix}-rate-limit"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${local.name_prefix}-web-acl"
    sampled_requests_enabled   = true
  }

  tags = merge(
    local.common_tags,
    { Name = var.web_acl_name }
  )
}

# ---------------------------------------------------------------------------
# WAFv2 <-> ALB Association
# ---------------------------------------------------------------------------
resource "aws_wafv2_web_acl_association" "alb" {
  resource_arn = aws_lb.this.arn
  web_acl_arn  = aws_wafv2_web_acl.this.arn
}

# ---------------------------------------------------------------------------
# Optional: WAF Logging to CloudWatch
# ---------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "waf" {
  name              = "aws-waf-logs-${local.name_prefix}"
  retention_in_days = var.log_retention_days

  tags = merge(
    local.common_tags,
    { Name = "aws-waf-logs-${local.name_prefix}" }
  )
}

resource "aws_wafv2_web_acl_logging_configuration" "this" {
  resource_arn            = aws_wafv2_web_acl.this.arn
  log_destination_configs = [aws_cloudwatch_log_group.waf.arn]
}
```

---

## `outputs.tf`

```hcl
output "web_acl_arn" {
  description = "ARN of the WAFv2 Web ACL."
  value       = aws_wafv2_web_acl.this.arn
}

output "web_acl_id" {
  description = "ID of the WAFv2 Web ACL."
  value       = aws_wafv2_web_acl.this.id
}

output "web_acl_name" {
  description = "Name of the WAFv2 Web ACL."
  value       = aws_wafv2_web_acl.this.name
}

output "alb_arn" {
  description = "ARN of the Application Load Balancer."
  value       = aws_lb.this.arn
}

output "alb_dns_name" {
  description = "Public DNS name of the Application Load Balancer."
  value       = aws_lb.this.dns_name
}

output "alb_security_group_id" {
  description = "Security group ID attached to the ALB."
  value       = aws_security_group.alb.id
}
```

---

## `terraform.tfvars.example`

```hcl
aws_region              = "us-east-1"
environment             = "prod"
project_name            = "checkout-service"
owner                   = "payments-team"
cost_center             = "CC-4821"
web_acl_name            = "checkout-service-prod-web-acl"
vpc_id                  = "vpc-0123456789abcdef0"
public_subnet_ids       = ["subnet-0aaa111", "subnet-0bbb222"]
alb_ingress_cidr_blocks = ["0.0.0.0/0"]
rate_limit_threshold    = 2000
```

---

## Design Notes / Best Practices Applied

| Practice | Implementation |
|---|---|
| **Consistent naming** | `local.name_prefix = "${project_name}-${environment}"` used across ALB, SG, WAF rules, and log group |
| **Cost allocation & ownership tags** | `common_tags` (Project, Environment, Owner, CostCenter, ManagedBy) applied via `default_tags` provider block + explicit `merge()` for `Name` |
| **Parameterized Web ACL name** | `var.web_acl_name` (required, validated for length) |
| **Output exposure** | `web_acl_arn`, `web_acl_id`, `web_acl_name`, plus ALB outputs for downstream use |
| **Security** | AWS Managed Rule Groups (Common, Known Bad Inputs, SQLi) + rate-based rule for DDoS/brute-force mitigation |
| **Observability** | CloudWatch metrics per rule + WAF logging configuration to a dedicated log group with configurable retention |
| **Safety** | `enable_deletion_protection` on ALB, input validation on `environment`, `web_acl_scope`, `web_acl_name` |
| **Modularity** | Clean separation of `versions.tf`, `variables.tf`, `main.tf`, `outputs.tf` for maintainability |

### Usage

```bash
terraform init
terraform plan -var-file="terraform.tfvars"
terraform apply -var-file="terraform.tfvars"
```

> **Note:** This assumes an existing VPC and public subnets. If you need the VPC/subnets provisioned as well, I can extend this configuration with a networking module.