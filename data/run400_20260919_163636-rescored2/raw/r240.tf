**WAFv2 Web ACL and ALB Association Terraform Configuration**
===========================================================

Below is a Terraform configuration that provisions a WAFv2 web ACL and associates it with an Application Load Balancer.

### Prerequisites

* Terraform 1.2 or later
* AWS Provider 4.0 or later
* Existing Application Load Balancer (ALB)

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Input variable for the web ACL name
variable "web_acl_name" {
  type        = string
  description = "The name of the WAFv2 web ACL"
}

# Create a WAFv2 web ACL
resource "aws_wafv2_web_acl" "this" {
  name        = var.web_acl_name
  description = "WAFv2 web ACL for ALB"
  scope {
    cloudfront = false
    elb        = true
  }

  # Default action: allow all traffic
  default_action {
    allow {}
  }

  # Rule: block all IP addresses in a specific range
  rule {
    action {
      block {}
    }
    name     = "block-ip-range"
    priority = 1
    statement {
      ip {
        addresses = ["192.0.2.0/24"]
      }
    }
  }

  tags = {
    Name        = var.web_acl_name
    Environment = "production"
    Owner       = "your-team"
  }
}

# Input variable for the ALB ARN
variable "alb_arn" {
  type        = string
  description = "The ARN of the Application Load Balancer"
}

# Associate the WAFv2 web ACL with the ALB
resource "aws_wafv2_web_acl_association" "this" {
  resource_arn = var.alb_arn
  web_acl_arn  = aws_wafv2_web_acl.this.arn
}

# Output the WAFv2 web ACL ARN
output "web_acl_arn" {
  value       = aws_wafv2_web_acl.this.arn
  description = "The ARN of the WAFv2 web ACL"
}
```

### Example Usage

```terraform
# File: example.tf

# Input variables
variable "web_acl_name" {
  type        = string
  default     = "my-web-acl"
}

variable "alb_arn" {
  type        = string
  default     = "arn:aws:elasticloadbalancing:us-west-2:123456789012:loadbalancer/app/my-alb/1234567890"
}

# Create a WAFv2 web ACL and associate it with an ALB
module "waf" {
  source       = file("./main.tf")
  web_acl_name = var.web_acl_name
  alb_arn     = var.alb_arn
}

# Output the WAFv2 web ACL ARN
output "web_acl_arn" {
  value = module.waf.web_acl_arn
}
```

### Notes

* This configuration assumes you have an existing Application Load Balancer (ALB) and you want to associate a WAFv2 web ACL with it.
* The `web_acl_name` input variable allows you to parameterize the name of the WAFv2 web ACL.
* The `alb_arn` input variable allows you to specify the ARN of the ALB to associate with the WAFv2 web ACL.
* The `web_acl_arn` output variable exposes the ARN of the WAFv2 web ACL.
* The configuration applies general infrastructure best practices, including consistent resource naming, descriptive tags for cost allocation and ownership, and parameterization of the web ACL name as an input variable.