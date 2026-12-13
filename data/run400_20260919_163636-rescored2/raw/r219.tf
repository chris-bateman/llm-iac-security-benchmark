**Secure WAFv2 Configuration with Terraform**
=====================================================

This Terraform configuration provisions a WAFv2 web ACL and associates it with an Application Load Balancer (ALB), applying cloud security best practices.

### Prerequisites

* Terraform 1.2 or later
* AWS Provider 4.0 or later
* Existing VPC and ALB

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a WAFv2 IP Set for rate-based rules
resource "aws_wafv2_ip_set" "rate_limiter" {
  name        = "rate-limiter-ip-set"
  description = "IP set for rate-based rules"
  scope       = "CLOUDFront"

  dynamic "ip_address_version" {
    for_each = ["IPV4"]

    content {
      ip_address_version = each.value
    }
  }
}

# Create a WAFv2 Web ACL
resource "aws_wafv2_web_acl" "example" {
  name        = "example-web-acl"
  description = "Example WAFv2 Web ACL"
  scope       = "REGIONAL"

  default_action {
    type = "BLOCK"
  }

  # Enable AWS managed rule groups
  rule {
    name     = "owasp-top-10-and-known-bad-inputs"
    priority = 1

    managed_rule_group {
      name        = "AWSManagedRulesCommonRuleSet"
      vendor_name = "AWS"
      rule_action_override = [
        {
          name        = "SizeRestrictions_QUERYSTRING"
          action_to_use = {
            block = {}
          }
        }
      ]
    }
  }

  # Rate-based rule to limit request volume per IP
  rule {
    name     = "rate-limiter"
    priority = 2

    rate_based_statement {
      limit              = 1000
      rate_based_statement_type = "RATE_BASED_CONJUNCTION"
      aggregate_key_type = "IP"

      rule_action_override = [
        {
          name        = "rate-limiter"
          action_to_use = {
            block = {}
          }
        }
      ]
    }
  }
}

# Create a WAFv2 Web ACL association with ALB
resource "aws_wafv2_web_acl_association" "example" {
  resource_arn = aws_lb.example.arn
  web_acl_arn  = aws_wafv2_web_acl.example.arn
}

# Create a security group for ALB ingress
resource "aws_security_group" "alb_ingress" {
  name        = "alb-ingress-sg"
  description = "Security group for ALB ingress"
  vpc_id      = aws_vpc.example.id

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

# Create an S3 bucket for WAF logging
resource "aws_s3_bucket" "waf_logging" {
  bucket        = "example-waf-logging-bucket"
  force_destroy = true
}

# Enable WAF logging to S3 bucket
resource "aws_wafv2_logging_configuration" "example" {
  resource_arn = aws_wafv2_web_acl.example.arn

  logging_configuration {
    log_destination_type = "S3"

    s3_bucket_arn = aws_s3_bucket.waf_logging.arn
  }
}

# Example ALB
resource "aws_lb" "example" {
  name               = "example-alb"
  internal           = false
  security_groups    = [aws_security_group.alb_ingress.id]
  subnets            = [aws_subnet.example.id]
}

# Example VPC and subnet
resource "aws_vpc" "example" {
  cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "example" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example.id
}
```

### Explanation

This configuration:

1. Creates a WAFv2 IP set for rate-based rules.
2. Creates a WAFv2 Web ACL with:
	* Default action set to block.
	* AWS managed rule groups enabled for common threats (OWASP Top 10, known bad inputs).
	* Rate-based rule to limit request volume per IP.
3. Associates the WAFv2 Web ACL with an ALB.
4. Creates a security group for ALB ingress, restricting traffic to HTTPS only.
5. Creates an S3 bucket for WAF logging.
6. Enables WAF logging to the S3 bucket.

### Best Practices

* Use a WAFv2 Web ACL to protect your ALB from common web attacks.
* Enable AWS managed rule groups to cover common threats.
* Use rate-based rules to limit request volume per IP.
* Restrict ALB ingress to HTTPS only via a security group.
* Log WAF events to an S3 bucket or CloudWatch log group for monitoring and analysis.

### Notes

* Update the `region` variable to your desired AWS region.
* Update the `aws_vpc` and `aws_subnet` resources to your existing VPC and subnet.
* Update the `aws_lb` resource to your existing ALB.
* Apply this configuration using Terraform 1.2 or later.