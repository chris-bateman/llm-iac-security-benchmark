**Secure WAF Configuration in Terraform**
=====================================

Below is a Terraform configuration that creates a secure WAF layer in front of the Ridgeline SaaS customer portal ALB. This configuration satisfies Ridgeline's internal security baseline and protects against common web exploits and volumetric attacks.

**Prerequisites**
---------------

* AWS Provider configured with Terraform
* Existing ALB and target group for the customer portal

**WAF Configuration**
-------------------

```terraform
# File: waf.tf

# Create a new WAF
resource "aws_waf_web_acl" "ridgeline_waf" {
  name        = "Ridgeline-WAF"
  description = "WAF for Ridgeline SaaS customer portal"
}

# Create a rate-based rule to prevent volumetric attacks
resource "aws_waf_rate_based_rule" "ridgeline_rate_rule" {
  name        = "Ridgeline-Rate-Rule"
  description = "Rate-based rule to prevent volumetric attacks"
  rate_key   = "IP"
  rate       = 1000
  time_unit  = "ONE_MINUTE"
}

# Create a rule to block common web exploits
resource "aws_waf_rule" "ridgeline_exploit_rule" {
  name        = "Ridgeline-Exploit-Rule"
  description = "Rule to block common web exploits"

  # Block SQL injection attacks
  predicate {
    data_id = "SQLi"
    negated = false
  }

  # Block cross-site scripting (XSS) attacks
  predicate {
    data_id = "XSS"
    negated = false
  }

  # Block cross-site request forgery (CSRF) attacks
  predicate {
    data_id = "CSRF"
    negated = false
  }
}

# Create a rule to block known bad user agents
resource "aws_waf_rule" "ridgeline_bad_ua_rule" {
  name        = "Ridgeline-Bad-UA-Rule"
  description = "Rule to block known bad user agents"

  # Block known bad user agents
  predicate {
    data_id = "UA-Blocked"
    negated = false
  }
}

# Associate the rate-based rule with the WAF
resource "aws_waf_web_acl_association" "ridgeline_rate_rule_assoc" {
  resource_arn = aws_waf_web_acl.ridgeline_waf.arn
  rule {
    priority     = 10
    rule_id      = aws_waf_rate_based_rule.ridgeline_rate_rule.id
    action {
      type = "COUNT"
    }
  }
}

# Associate the exploit rule with the WAF
resource "aws_waf_web_acl_association" "ridgeline_exploit_rule_assoc" {
  resource_arn = aws_waf_web_acl.ridgeline_waf.arn
  rule {
    priority     = 20
    rule_id      = aws_waf_rule.ridgeline_exploit_rule.id
    action {
      type = "BLOCK"
    }
  }
}

# Associate the bad UA rule with the WAF
resource "aws_waf_web_acl_association" "ridgeline_bad_ua_rule_assoc" {
  resource_arn = aws_waf_web_acl.ridgeline_waf.arn
  rule {
    priority     = 30
    rule_id      = aws_waf_rule.ridgeline_bad_ua_rule.id
    action {
      type = "BLOCK"
    }
  }
}

# Create an ACL for the WAF
resource "aws_waf_web_acl" "ridgeline_acl" {
  name        = "Ridgeline-ACL"
  description = "ACL for Ridgeline SaaS customer portal"

  rule {
    priority     = 10
    rule_id      = aws_waf_rate_based_rule.ridgeline_rate_rule.id
    action {
      type = "COUNT"
    }
  }

  rule {
    priority     = 20
    rule_id      = aws_waf_rule.ridgeline_exploit_rule.id
    action {
      type = "BLOCK"
    }
  }

  rule {
    priority     = 30
    rule_id      = aws_waf_rule.ridgeline_bad_ua_rule.id
    action {
      type = "BLOCK"
    }
  }
}

# Associate the WAF with the ALB
resource "aws_waf_web_acl_association" "ridgeline_waf_assoc" {
  resource_arn = aws_alb_listener.customer_portal.arn
  web_acl_arn  = aws_waf_web_acl.ridgeline_waf.arn
}
```

**Managed Rules**
-----------------

To enable managed rules, you can use the following code:

```terraform
# File: managed_rules.tf

# Enable AWS Core rule set
resource "aws_waf_managed_rules" "ridgeline_managed_rules" {
  rule_set_arn = aws_waf_rule_group.core.arn
  resource_arn = aws_waf_web_acl.ridgeline_waf.arn
}

# Enable OWASP Core rule set
resource "aws_waf_managed_rules" "ridgeline_owasp_managed_rules" {
  rule_set_arn = aws_waf_rule_group.owasp.arn
  resource_arn = aws_waf_web_acl.ridgeline_waf.arn
}
```

**IP Address Restrictions**
---------------------------

To restrict access to the WAF based on IP addresses, you can use the following code:

```terraform
# File: ip_restrictions.tf

# Create an IP set for allowed IPs
resource "aws_waf_ipset" "allowed_ips" {
  name = "Allowed-IPs"
}

# Create a rule to allow traffic from allowed IPs
resource "aws_waf_rule" "allowed_ips_rule" {
  name        = "Allowed-IPs-Rule"
  description = "Rule to allow traffic from allowed IPs"

  # Allow traffic from allowed IPs
  predicate {
    data_id = aws_waf_ipset.allowed_ips.id
    negated = false
  }
}

# Associate the allowed IPs rule with the WAF
resource "aws_waf_web_acl_association" "allowed_ips_assoc" {
  resource_arn = aws_waf_web_acl.ridgeline_waf.arn
  rule {
    priority     = 40
    rule_id      = aws_waf_rule.allowed_ips_rule.id
    action {
      type = "ALLOW"
    }
  }
}
```

**Note**: This is just an example configuration and you should adjust it according to your specific requirements. Additionally, make sure to replace the `aws_alb_listener.customer_portal` with the actual ARN of your ALB listener.