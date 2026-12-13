Absolutely—here’s a clean Terraform example that:

1. Creates a **WAFv2 Web ACL** (regional scope), and  
2. Associates it with an **Application Load Balancer (ALB)**.

```hcl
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

############################
# Variables
############################
variable "aws_region" {
  description = "AWS region for regional WAF and ALB"
  type        = string
  default     = "us-east-1"
}

variable "alb_arn" {
  description = "ARN of the existing Application Load Balancer"
  type        = string
}

variable "name_prefix" {
  description = "Prefix used for naming resources"
  type        = string
  default     = "example"
}

############################
# WAFv2 Web ACL
############################
resource "aws_wafv2_web_acl" "alb_waf" {
  name        = "${var.name_prefix}-alb-web-acl"
  description = "WAFv2 Web ACL for ALB"
  scope       = "REGIONAL" # Required for ALB

  default_action {
    allow {}
  }

  # Example AWS Managed Rule Group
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
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name_prefix}-common-rules"
      sampled_requests_enabled   = true
    }
  }

  # Optional second managed group example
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
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name_prefix}-bad-inputs"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name_prefix}-alb-web-acl"
    sampled_requests_enabled   = true
  }

  tags = {
    Name        = "${var.name_prefix}-alb-web-acl"
    Environment = "prod"
  }
}

############################
# Associate Web ACL to ALB
############################
resource "aws_wafv2_web_acl_association" "alb_assoc" {
  resource_arn = var.alb_arn
  web_acl_arn  = aws_wafv2_web_acl.alb_waf.arn
}

############################
# Outputs
############################
output "web_acl_arn" {
  value       = aws_wafv2_web_acl.alb_waf.arn
  description = "ARN of the created WAFv2 Web ACL"
}
```

### Usage
Create a `terraform.tfvars` (or pass via CLI):

```hcl
aws_region = "us-east-1"
alb_arn    = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/app/my-alb/50dc6c495c0c9188"
name_prefix = "myapp"
```

Then run:

```bash
terraform init
terraform plan
terraform apply
```

If you want, I can also provide a version that **creates the ALB in the same Terraform config** (instead of passing `alb_arn`).