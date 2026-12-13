Absolutely — here’s a clean Terraform example that creates an **AWS WAFv2 Web ACL**, associates it with an **Application Load Balancer**, follows consistent naming/tagging conventions, and outputs the Web ACL ARN.

### `versions.tf`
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
```

### `variables.tf`
```hcl
variable "project" {
  description = "Project or application name used for resource naming and tags."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g., dev, test, prod)."
  type        = string
}

variable "owner" {
  description = "Owner of the infrastructure (team or individual)."
  type        = string
}

variable "cost_center" {
  description = "Cost center identifier for cost allocation."
  type        = string
}

variable "alb_arn" {
  description = "ARN of the existing Application Load Balancer to protect."
  type        = string
}

variable "web_acl_name" {
  description = "Name of the WAFv2 Web ACL."
  type        = string

  validation {
    condition     = length(var.web_acl_name) >= 3 && length(var.web_acl_name) <= 128
    error_message = "web_acl_name must be between 3 and 128 characters."
  }
}

variable "tags" {
  description = "Additional tags to apply to all resources."
  type        = map(string)
  default     = {}
}
```

### `main.tf`
```hcl
locals {
  # Consistent naming prefix
  name_prefix = "${var.project}-${var.environment}"

  common_tags = merge(
    {
      Name        = "${local.name_prefix}-${var.web_acl_name}"
      Project     = var.project
      Environment = var.environment
      Owner       = var.owner
      CostCenter  = var.cost_center
      ManagedBy   = "Terraform"
    },
    var.tags
  )
}

resource "aws_wafv2_web_acl" "this" {
  name        = "${local.name_prefix}-${var.web_acl_name}"
  description = "WAFv2 Web ACL for ALB (${var.project}/${var.environment})"
  scope       = "REGIONAL" # Required for ALB

  default_action {
    allow {}
  }

  # Example AWS managed rule set (good baseline protection)
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 10

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }

    override_action {
      none {}
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name_prefix}-common-rules"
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

resource "aws_wafv2_web_acl_association" "alb" {
  resource_arn = var.alb_arn
  web_acl_arn  = aws_wafv2_web_acl.this.arn
}
```

### `outputs.tf`
```hcl
output "web_acl_arn" {
  description = "ARN of the created WAFv2 Web ACL."
  value       = aws_wafv2_web_acl.this.arn
}
```

---

If you want, I can also provide a `terraform.tfvars` example and a module version of this so you can reuse it across environments.