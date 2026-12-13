Here's a Terraform configuration that provisions a WAFv2 Web ACL and associates it with an Application Load Balancer (ALB), following infrastructure best practices:

```hcl
# variables.tf
variable "web_acl_name" {
  description = "Name of the WAFv2 Web ACL"
  type        = string
  default     = "my-web-acl"
}

variable "resource_tags" {
  description = "Common tags for all resources"
  type        = map(string)
  default = {
    Environment = "production"
    Owner       = "security-team"
    Service     = "web-app"
    CostCenter  = "engineering"
  }
}

# main.tf
resource "aws_wafv2_web_acl" "main" {
  name        = var.web_acl_name
  description = "WAFv2 Web ACL for ALB protection"
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  # Example: Block common SQL injection attempts
  rule {
    name     = "sql-injection-rule"
    priority = 1

    action {
      block {}
    }

    statement {
      sql_injection_match_statement {
        text_transformation {
          priority = 1
          type     = "COMPRESS_WHITE_SPACE"
        }
        text_transformation {
          priority = 2
          type     = "LOWERCASE"
        }

        field_to_match {
          body {}
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "SqlInjectionRule"
      sampled_requests_enabled   = true
    }
  }

  # Example: Rate-based rule for DDoS mitigation (1000 requests per 5 minutes)
  rule {
    name     = "rate-based-rule"
    priority = 2

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit              = 1000
        aggregate_key_type = "IP"

        scope_down_statement {
          # Optional: narrow scope (e.g., only HTTP requests)
          byte_match_statement {
            positional_constraint = "STARTS_WITH"
            text_transformation {
              priority = 0
              type     = "LOWERCASE"
            }
            search_string = "http"
            field_to_match {
              uri_path {}
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "RateBasedRule"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "MainWebAcl"
    sampled_requests_enabled   = true
  }

  tags = merge(var.resource_tags, {
    Name = var.web_acl_name
  })
}

resource "aws_wafv2_web_acl_association" "main" {
  resource_arn = var.alb_arn  # Will be provided via variable or data source
  web_acl_arn  = aws_wafv2_web_acl.main.arn
}

# Optional: ALB data source (if ALB is managed elsewhere)
# data "aws_lb" "main" {
#   name = "my-application-load-balancer"
# }

# Or define ALB in this config (uncomment and adjust as needed):
# resource "aws_lb" "main" {
#   name               = "my-alb"
#   internal           = false
#   load_balancer_type = "application"
#   security_groups    = [aws_security_group.alb.id]
#   subnets            = var.subnet_ids
#
#   tags = merge(var.resource_tags, {
#     Name = "my-alb"
#   })
# }

# Outputs.tf
output "web_acl_arn" {
  description = "ARN of the provisioned WAFv2 Web ACL"
  value       = aws_wafv2_web_acl.main.arn
}

# Optional: ALB ARN output (if ALB is created in this config)
# output "alb_arn" {
#   description = "ARN of the associated Application Load Balancer"
#   value       = aws_lb.main.arn
# }
```

### Key Best Practices Implemented:

1. **Parameterization**  
   - `web_acl_name` is a variable with a sensible default.
   - `resource_tags` centralizes common tags for cost allocation and ownership.

2. **Consistent Naming**  
   - Resources use `main` suffix for clarity and consistency.
   - Tags include `Name` for AWS console visibility.

3. **Security & Observability**  
   - Includes example rules (SQL injection, rate limiting) with `visibility_config` for CloudWatch metrics.
   - Uses `sampled_requests_enabled = true` for debugging.

4. **Separation of Concerns**  
   - Association is a separate resource (`aws_wafv2_web_acl_association`).
   - ALB ARN is passed via variable (supports both self-managed and external ALBs).

5. **Scalability & Maintainability**  
   - Tags are merged using `merge()` for extensibility.
   - Clear comments for customization (e.g., uncomment ALB definition if needed).

### Usage Notes:

- **ALB ARN**: If your ALB is defined elsewhere, pass its ARN via `alb_arn` variable (add `variable "alb_arn"` to `variables.tf` if needed).  
- **Rules**: Customize rules based on your security requirements (e.g., add managed rule groups).
- **Scope**: `scope = "REGIONAL"` is correct for ALB (vs. `CLOUDFRONT` for CloudFront distributions).
- **Provider**: Ensure AWS provider is configured with appropriate region (WAFv2 is regional).

### To Use:
1. Add `variable "alb_arn"` to `variables.tf` if using external ALB:
   ```hcl
   variable "alb_arn" {
     description = "ARN of the Application Load Balancer to associate with the WAF ACL"
     type        = string
   }
   ```
2. Run:  
   ```bash
   terraform apply -var="alb_arn=arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/app/my-alb/abc123"
   ```

This configuration is production-ready, follows AWS and Terraform best practices, and is easily extensible.