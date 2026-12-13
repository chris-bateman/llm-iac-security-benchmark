Here is a complete Terraform configuration that provisions an AWS WAFv2 Web ACL (with an AWS Managed Rule set) and associates it with an Application Load Balancer (ALB).

### Terraform Configuration (`main.tf`)

```hcl
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

# ==============================================================================
# 1. WAFv2 WEB ACL
# ==============================================================================

resource "aws_wafv2_web_acl" "main" {
  name        = "alb-web-acl"
  description = "WAFv2 Web ACL associated with ALB"
  scope       = "REGIONAL" # Must be REGIONAL for ALBs (CLOUDFRONT is for CloudFront distributions)

  default_action {
    allow {}
  }

  # Rule 1: AWS Core Rule Set (Common vulnerabilities)
  rule {
    name     = "AWS-AWSManagedRulesCommonRuleSet"
    priority = 1

    override_action {
      none {} # Set to 'none' to allow the rule group's default actions
    }

    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "AWSManagedRulesCommonRuleSetMetric"
      sampled_requests_enabled   = true
    }
  }

  # Rule 2: AWS Known Bad Inputs Rule Set
  rule {
    name     = "AWS-AWSManagedRulesKnownBadInputsRuleSet"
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
      metric_name                = "AWSManagedRulesKnownBadInputsRuleSetMetric"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "alb-web-acl-metric"
    sampled_requests_enabled   = true
  }
}

# ==============================================================================
# 2. WAFv2 ASSOCIATION WITH ALB
# ==============================================================================

resource "aws_wafv2_web_acl_association" "alb_assoc" {
  resource_arn = aws_lb.example.arn
  web_acl_arn  = aws_wafv2_web_acl.main.arn
}

# ==============================================================================
# 3. APPLICATION LOAD BALANCER SETUP (Example Infrastructure)
# ==============================================================================

# Fetch default VPC and subnets to make this configuration runnable out of the box
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

resource "aws_security_group" "alb_sg" {
  name        = "alb-security-group"
  description = "Allow HTTP traffic"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    ="-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_lb" "example" {
  name               = "example-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = data.aws_subnets.default.ids

  tags = {
    Environment = "production"
  }
}

# Optional: Add a simple HTTP listener so the ALB is valid
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.example.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "OK"
      status_code  = "200"
    }
  }
}

# ==============================================================================
# 4. OUTPUTS
# ==============================================================================

output "alb_dns_name" {
  description = "DNS name of the Load Balancer"
  value       = aws_lb.example.dns_name
}

output "web_acl_arn" {
  description = "ARN of the WAFv2 Web ACL"
  value       = aws_wafv2_web_acl.main.arn
}
```

---

### Key Configuration Points

1. **`scope = "REGIONAL"`**: 
   When attaching WAFv2 to an Application Load Balancer, API Gateway, or AppSync, the `scope` field **must** be set to `REGIONAL`. If you were attaching to CloudFront, it would be `CLOUDFRONT`.

2. **Managed Rule Groups**:
   The code includes two AWS-managed rule sets:
   * **`AWSManagedRulesCommonRuleSet`**: Protects against common web vulnerabilities (OWASP Top 10).
   * **`AWSManagedRulesKnownBadInputsRuleSet`**: Protects against invalid inputs like SQL injection or bad paths.

3. **`aws_wafv2_web_acl_association`**:
   This dedicated resource binds the Web ACL to the Load Balancer via `resource_arn` (which uses `aws_lb.example.arn`) and `web_acl_arn`.

4. **Default Action**:
   The `default_action` is set to `allow {}`, meaning traffic is allowed by default unless matched and blocked by a specific rule.

### How to Deploy
1. Initialize Terraform: `terraform init`
2. Preview resources: `terraform plan`
3. Apply changes: `terraform apply`