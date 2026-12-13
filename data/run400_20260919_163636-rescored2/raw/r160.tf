Here is a complete, production-ready Terraform configuration that provisions an AWS WAFv2 Web ACL, creates an Application Load Balancer (ALB), and associates them.

It incorporates standard infrastructure best practices including parameterized inputs, structured tagging for cost control/ownership, explicit provider versions, and output attributes.

```hcl
# ------------------------------------------------------------------------------
# Terraform & Provider Configuration
# ------------------------------------------------------------------------------
terraform {
  required_version = ">= 1.3.0"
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

# ------------------------------------------------------------------------------
# Input Variables
# ------------------------------------------------------------------------------
variable "aws_region" {
  description = "AWS Region to deploy resources into."
  type        = string
  default     = "us-east-1"
}

variable "web_acl_name" {
  description = "The name of the WAFv2 Web ACL."
  type        = string
  default     = "app-production-web-acl"
}

variable "environment" {
  description = "Target deployment environment (e.g. prod, staging, dev)."
  type        = string
  default     = "production"
}

variable "owner" {
  description = "Team or individual responsible for managing these resources."
  type        = string
  default     = "secops"
}

variable "project" {
  description = "Name of the project or workload."
  type        = string
  default     = "core-infrastructure"
}

variable "cost_center" {
  description = "Cost center identification tag for billing allocation."
  type        = string
  default     = "cc-1042"
}

# ------------------------------------------------------------------------------
# Local Variables (Standardized Tagging & Naming)
# ------------------------------------------------------------------------------
locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = {
    Environment = var.environment
    Owner       = var.owner
    Project     = var.project
    CostCenter  = var.cost_center
    ManagedBy   = "Terraform"
  }
}

# ------------------------------------------------------------------------------
# Networking & ALB Dependencies (Default VPC Lookup for demonstration)
# ------------------------------------------------------------------------------
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# Security Group for the Load Balancer
resource "aws_security_group" "alb_sg" {
  name        = "${local.name_prefix}-alb-sg"
  description = "Allow inbound HTTP/HTTPS traffic to ALB"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "Allow HTTP from internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.name_prefix}-alb-sg"
    }
  )
}

# Application Load Balancer
resource "aws_lb" "app" {
  name               = "${local.name_prefix}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = data.aws_subnets.default.ids

  tags = merge(
    local.common_tags,
    {
      Name = "${local.name_prefix}-alb"
    }
  )
}

# ------------------------------------------------------------------------------
# WAFv2 Web ACL
# ------------------------------------------------------------------------------
resource "aws_wafv2_web_acl" "main" {
  name        = var.web_acl_name
  description = "Regional Web ACL for Application Load Balancer security enforcement."
  scope       = "REGIONAL" # Required for ALB association (use CLOUDFRONT for CloudFront distribution)

  default_action {
    allow {}
  }

  # Rule 1: AWS Managed Common Rule Set (OWASP Top 10 protection)
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 10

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
      metric_name                = "${var.web_acl_name}-AWSCommonRules"
      sampled_requests_enabled   = true
    }
  }

  # Rule 2: AWS Managed Known Bad Inputs Rule Set
  rule {
    name     = "AWSManagedRulesKnownBadInputsRuleSet"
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
      metric_name                = "${var.web_acl_name}-KnownBadInputs"
      sampled_requests_enabled   = true
    }
  }

  # Web ACL Level CloudWatch Metrics Configuration
  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = var.web_acl_name
    sampled_requests_enabled   = true
  }

  tags = merge(
    local.common_tags,
    {
      Name = var.web_acl_name
    }
  )
}

# ------------------------------------------------------------------------------
# WAFv2 Web ACL Association
# ------------------------------------------------------------------------------
resource "aws_wafv2_web_acl_association" "alb_assoc" {
  resource_arn = aws_lb.app.arn
  web_acl_arn  = aws_wafv2_web_acl.main.arn
}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------
output "web_acl_arn" {
  description = "The Amazon Resource Name (ARN) of the provisioned WAFv2 Web ACL."
  value       = aws_wafv2_web_acl.main.arn
}

output "web_acl_id" {
  description = "The ID of the provisioned WAFv2 Web ACL."
  value       = aws_wafv2_web_acl.main.id
}

output "alb_arn" {
  description = "The ARN of the provisioned Application Load Balancer."
  value       = aws_lb.app.arn
}
```

### Key Highlights of this Configuration:
1. **Scope (`REGIONAL`)**: Standard for regional resources like ALBs and API Gateways (vs. `CLOUDFRONT`).
2. **Managed Rule Groups**: Provisions AWS-managed rules (`AWSManagedRulesCommonRuleSet` and `AWSManagedRulesKnownBadInputsRuleSet`) to defend against common HTTP threats.
3. **Structured Tagging**: Combines a system of input variables and standard tags merged via `locals` to ensure consistent tag structures for billing (`CostCenter`), lifecycle (`Environment`), and governance (`Owner`).
4. **Output Exposure**: Safely exports `web_acl_arn` and `web_acl_id` for use in parent modules or output inspection.