**WAFv2 Web ACL and Application Load Balancer Configuration in Terraform**

Below is an example Terraform configuration that provisions a WAFv2 web ACL and associates it with an Application Load Balancer.

### Prerequisites

*   AWS Provider configured with Terraform
*   Existing VPC and subnets

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a WAFv2 IP Set
resource "aws_wafv2_ip_set" "example" {
  name               = "example-ip-set"
  description        = "Example IP set"
  scope              = "REGIONAL"
  ip_address_version = "IPV4"

  # List of IP addresses or CIDR blocks
  addresses = ["192.0.2.0/24", "198.51.100.0/24"]
}

# Create a WAFv2 Rule
resource "aws_wafv2_rule" "example" {
  name     = "example-rule"
  scope    = "REGIONAL"
  priority = 1

  action {
    count = {}
  }

  condition {
    ip {
      ip_set_arn = aws_wafv2_ip_set.example.arn
    }
  }
}

# Create a WAFv2 Web ACL
resource "aws_wafv2_web_acl" "example" {
  name     = "example-web-acl"
  scope    = "REGIONAL"
  rule {
    action {
      allow {}
    }
    priority = 10
    rule_id  = "example-rule"
    rule_arn  = aws_wafv2_rule.example.arn
  }
}

# Create an Application Load Balancer
resource "aws_lb" "example" {
  name               = "example-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.example.id]
  subnets            = [aws_subnet.example.id]
}

# Create a Security Group for the ALB
resource "aws_security_group" "example" {
  name        = "example-alb-sg"
  description = "Security group for example ALB"
  vpc_id      = aws_vpc.example.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create a VPC
resource "aws_vpc" "example" {
  cidr_block = "10.0.0.0/16"
}

# Create a Subnet
resource "aws_subnet" "example" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example.id
  availability_zone = "us-west-2a"
}

# Associate WAFv2 Web ACL with ALB
resource "aws_wafv2_web_acl_association" "example" {
  resource_arn = aws_lb.example.arn
  web_acl_arn  = aws_wafv2_web_acl.example.arn
}
```

### Explanation

*   The configuration starts by specifying the AWS provider and region.
*   It then creates a WAFv2 IP set, which is a collection of IP addresses or CIDR blocks.
*   A WAFv2 rule is created, which defines the conditions and actions for the rule. In this case, the rule checks if the IP address is in the IP set and counts the requests if it is.
*   A WAFv2 web ACL is created, which is a collection of rules. The web ACL has a single rule that allows all requests.
*   An Application Load Balancer (ALB) is created, along with a security group and a VPC.
*   Finally, the WAFv2 web ACL is associated with the ALB using the `aws_wafv2_web_acl_association` resource.

### Usage

1.  Initialize Terraform: `terraform init`
2.  Apply the configuration: `terraform apply`

This will create the WAFv2 web ACL and associate it with the Application Load Balancer. You can modify the configuration to suit your needs. Make sure to replace the placeholder values with your actual AWS credentials and region.