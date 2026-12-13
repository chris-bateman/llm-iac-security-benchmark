Here's a Terraform configuration that provisions an AWS WAFv2 Web ACL and associates it with an Application Load Balancer (ALB). This example includes:

- A WAFv2 Web ACL with a basic rate-based rule (to prevent excessive requests) and a managed rule group (AWSManagedRulesCommonRuleSet)
- A CloudWatch metric dimension for monitoring
- Association with an ALB via the `aws_wafv2_web_acl_association` resource

> **Note**: WAFv2 is region-specific, and the Web ACL must be created in the **same region** as the ALB.

```hcl
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1" # Change to your ALB's region
}

# Optional: ALB (for demonstration; replace with your existing ALB ARN)
resource "aws_lb" "example" {
  name               = "example-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = data.aws_subnets.default.ids
}

resource "aws_security_group" "alb_sg" {
  name        = "alb-security-group"
  description = "Allow HTTP/HTTPS for ALB"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Data sources for VPC and subnets (adjust as needed)
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# WAFv2 Web ACL (Regional scope for ALB)
resource "aws_wafv2_web_acl" "example" {
  name        = "example-web-acl"
  description = "Web ACL for ALB protection"
  scope       = "REGIONAL" # Required for ALB association

  # CloudWatch metrics (optional but recommended)
  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "exampleWebACLMetric"
    sampled_requests_enabled   = true
  }

  # Default action: Allow traffic unless blocked by rules
  default_action {
    allow {}
  }

  # Rule 1: Rate-based rule (e.g., block if > 1000 requests/5min from single IP)
  rule {
    name     = "RateLimitRule"
    priority = 1

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = 1000
        aggregate_key_type = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RateLimitRuleMetric"
      sampled_requests_enabled   = true
    }
  }

  # Rule 2: AWS Managed Rules Common Rule Set (free tier)
  rule {
    name     = "AWSManagedRulesCommonRuleSet"
    priority = 2

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
        # Optional: exclude specific rules if needed
        # excluded_rule {
        #   name = "NoUserAgent_HEADER"
        # }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesCommonRuleSetMetric"
      sampled_requests_enabled   = true
    }
  }
}

# Associate WAFv2 Web ACL with ALB
resource "aws_wafv2_web_acl_association" "example" {
  resource_arn = aws_lb.example.arn  # ALB ARN
  web_acl_arn  = aws_wafv2_web_acl.example.arn
}

# Optional: Output the Web ACL ARN for reference
output "web_acl_arn" {
  value = aws_wafv2_web_acl.example.arn
}
```

### Key Notes:

1. **Scope**: Use `scope = "REGIONAL"` for ALBs (not `CLOUDFRONT`).
2. **Region**: Ensure the provider region matches the ALB’s region.
3. **Managed Rule Group**: `AWSManagedRulesCommonRuleSet` is free and covers common attack patterns (SQLi, XSS, etc.). You can add other managed rule groups (e.g., `AWSManagedRulesKnownBadInputsRuleSet`, `AWSManagedRulesAnonymousIpList`) as needed.
4. **Rule Priority**: Lower `priority` values are evaluated first. Rules are processed in order until a match occurs.
5. **Association**: The `aws_wafv2_web_acl_association` resource links the ACL to the ALB. You can associate **one Web ACL per ALB**.
6. **Cost**: WAFv2 has a small hourly cost per Web ACL + charges for rules and requests (see [AWS WAF pricing](https://aws.amazon.com/waf/pricing/)).

### To Use with an Existing ALB:
Replace the `aws_lb.example` block and its dependencies with:
```hcl
# Example: reference existing ALB
data "aws_lb" "existing" {
  name = "my-existing-alb"
}

resource "aws_wafv2_web_acl_association" "example" {
  resource_arn = data.aws_lb.existing.arn
  web_acl_arn  = aws_wafv2_web_acl.example.arn
}
```

Let me know if you'd like to add IP set rules, geo match, or custom rules!