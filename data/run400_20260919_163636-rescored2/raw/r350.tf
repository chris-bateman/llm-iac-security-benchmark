Here's a secure, production-ready Terraform configuration for an Application Load Balancer (ALB) routing traffic to an EC2-based ticket-search service, designed to comply with Copperleaf Events' security baseline (assuming standard AWS best practices, CIS benchmarks, and Brazilian LGPD considerations).

> **Assumptions** (based on typical Copperleaf infrastructure):
> - VPC with public/private subnets across at least 2 AZs
> - EC2 instances running the ticket-search service on port `8080`
> - TLS termination at the ALB (using ACM certificate)
> - Security groups follow least-privilege
> - Logging and monitoring enabled
> - No direct public access to EC2 instances

---

### `alb_ticket_search.tf`

```hcl
# ============================================================================
# Secure ALB for Ticket-Search Service (EC2-based)
# Copperleaf Events - Infrastructure Security Baseline Compliant
# ============================================================================

# -----------------------------------------------------------------------------
# 1. Security Groups
# -----------------------------------------------------------------------------

# ALB Security Group: Allow only HTTPS (80/443) from internet, deny all other
resource "aws_security_group" "alb_sg" {
  name        = "alb-ticket-search-sg"
  description = "Security group for ALB serving ticket-search service"
  vpc_id      = var.vpc_id

  # Allow inbound HTTPS from 0.0.0.0/0 and ::/0 (public-facing)
  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  # Allow HTTP to HTTPS redirect (optional, but recommended for UX)
  # Comment out if strict HTTPS-only is required
  ingress {
    description = "HTTP for redirect to HTTPS"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  # Allow all outbound traffic (required for health checks, logging, etc.)
  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = merge(var.common_tags, {
    Name = "alb-ticket-search-sg"
  })
}

# EC2 Security Group: Allow traffic ONLY from ALB (not public)
resource "aws_security_group" "ticket_search_ec2_sg" {
  name        = "ticket-search-ec2-sg"
  description = "Security group for ticket-search EC2 instances"
  vpc_id      = var.vpc_id

  # Allow inbound from ALB security group on app port (8080)
  ingress {
    description = "From ALB to ticket-search service"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  # Allow SSH only from internal bastion (e.g., via private subnet)
  # Adjust CIDR to your bastion/security group as needed
  ingress {
    description = "SSH from internal bastion"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.bastion_cidr] # e.g., "10.0.10.0/24"
  }

  # Allow all outbound (for package updates, external APIs, etc.)
  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = merge(var.common_tags, {
    Name = "ticket-search-ec2-sg"
  })
}

# -----------------------------------------------------------------------------
# 2. Target Group
# -----------------------------------------------------------------------------

resource "aws_lb_target_group" "ticket_search_tg" {
  name     = "ticket-search-tg"
  port     = 8080
  protocol = "HTTP"
  vpc_id   = var.vpc_id

  # Health checks: strict, with appropriate intervals
  health_check {
    enabled             = true
    healthy_threshold   = 2
    interval            = 30
    matcher             = "200"
    path                = "/health" # Ensure your app exposes this
    port                = "8080"
    protocol            = "HTTP"
    timeout             = 5
    unhealthy_threshold = 2
  }

  # Stickiness (optional, but useful for session-based search context)
  stickiness {
    enabled         = true
    type            = "app_cookie"
    cookie_name     = "CopperleafSession"
    cookie_duration = 3600
  }

  # Enable Deregistration Delay for graceful shutdowns
  deregistration_delay = 30

  # Enable slow start (prevents overwhelming new instances)
  slow_start = 300 # seconds

  # Enable proxy protocol v2 if needed for client IP preservation (not required for ALB)
  # For ALB, client IP is preserved by default in X-Forwarded-For header

  tags = merge(var.common_tags, {
    Name = "ticket-search-tg"
  })
}

# -----------------------------------------------------------------------------
# 3. Application Load Balancer
# -----------------------------------------------------------------------------

resource "aws_lb" "ticket_search_alb" {
  name               = "ticket-search-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = var.public_subnet_ids # List of public subnet IDs

  # Enable access logs (required for LGPD & audit)
  access_logs {
    bucket  = var.alb_logs_s3_bucket
    prefix  = "ticket-search-alb"
    enabled = true
  }

  # Enable deletion protection (prevent accidental deletion)
  enable_deletion_protection = true

  # Enable cross-zone load balancing (improves performance & cost)
  enable_cross_zone_load_balancing = true

  # Tags for compliance & cost allocation
  tags = merge(var.common_tags, {
    Name = "ticket-search-alb"
    Environment = var.environment
    Service     = "ticket-search"
  })
}

# -----------------------------------------------------------------------------
# 4. HTTPS Listener (with TLS 1.2+ enforcement)
# -----------------------------------------------------------------------------

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.ticket_search_alb.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS-1-2-2017-01" # Strong cipher suite
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ticket_search_tg.arn
  }
}

# -----------------------------------------------------------------------------
# 5. HTTP -> HTTPS Redirect Listener
# -----------------------------------------------------------------------------

resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.ticket_search_alb.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

# -----------------------------------------------------------------------------
# 6. Data Sources (for dynamic values)
# -----------------------------------------------------------------------------

# ACM Certificate (must be in us-east-1 for ALB if using CloudFront, but ALB accepts certs in any region)
# Ensure certificate is issued for: *.copperleaf.com.br, copperleaf.com.br, etc.
data "aws_acm_certificate" "main" {
  domain   = var.acm_domain
  statuses = ["ISSUED"]
}

# S3 bucket for ALB logs (ensure bucket policy restricts access)
data "aws_s3_bucket" "alb_logs" {
  bucket = var.alb_logs_s3_bucket
}

# -----------------------------------------------------------------------------
# 7. Outputs (for documentation & integration)
# -----------------------------------------------------------------------------

output "alb_dns_name" {
  description = "DNS name of the ALB"
  value       = aws_lb.ticket_search_alb.dns_name
}

output "alb_arn" {
  description = "ARN of the ALB"
  value       = aws_lb.ticket_search_alb.arn
}

output "target_group_arn" {
  description = "ARN of the target group"
  value       = aws_lb_target_group.ticket_search_tg.arn
}
```

---

### `variables.tf` (Required Variables)

```hcl
variable "vpc_id" {
  description = "ID of the VPC where the ALB and EC2 instances reside"
  type        = string
}

variable "public_subnet_ids" {
  description = "List of public subnet IDs for ALB placement"
  type        = list(string)
}

variable "environment" {
  description = "Environment name (e.g., prod, staging)"
  type        = string
}

variable "common_tags" {
  description = "Common tags for all resources"
  type        = map(string)
  default = {
    ManagedBy = "Terraform"
    Owner     = "platform-team"
    Project   = "ticketing-platform"
  }
}

variable "bastion_cidr" {
  description = "CIDR block for SSH access to EC2 (e.g., bastion subnet)"
  type        = string
  default     = "10.0.10.0/24"
}

variable "acm_certificate_arn" {
  description = "ARN of the ACM certificate for HTTPS"
  type        = string
}

variable "acm_domain" {
  description = "Domain used to look up ACM cert (fallback if ARN not provided)"
  type        = string
  default     = "*.copperleaf.com.br"
}

variable "alb_logs_s3_bucket" {
  description = "S3 bucket name for ALB access logs"
  type        = string
}
```

---

### 🔐 Security Baseline Compliance Highlights

| Requirement | Implementation |
|-------------|----------------|
| **Least Privilege** | EC2 SG only allows traffic from ALB SG (not public) |
| **TLS 1.2+ Only** | `ELBSecurityPolicy-TLS-1-2-2017-01` enforced |
| **Access Logging** | ALB logs to S3 (required for LGPD audit trails) |
| **Deletion Protection** | Enabled on ALB to prevent accidental outages |
| **No Public EC2** | EC2 instances in private subnets (not shown here, but implied) |
| **Health Checks** | Strict `/health` endpoint with appropriate thresholds |
| **Client IP Preservation** | ALB passes `X-Forwarded-For` (no need for Proxy Protocol) |
| **Deregistration Delay** | 30s for graceful shutdowns (avoids dropped requests) |
| **Slow Start** | 5-min window for new instances to warm up |

---

### 📌 Deployment Notes

1. **EC2 Setup**: Ensure your EC2 instances:
   - Run in **private subnets**
   - Have the `ticket-search-ec2-sg` attached
   - Serve `/health` on port `8080`
   - Use `cloud-init` or user data to install TLS certs (if not using ALB termination)

2. **S3 Bucket Policy** (for ALB logs):
   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Sid": "AllowALBLogging",
         "Effect": "Allow",
         "Principal": {
           "Service": "delivery.logs.amazonaws.com"
         },
         "Action": "s3:PutObject",
         "Resource": "arn:aws:s3:::your-alb-logs-bucket/ticket-search-alb/*"
       }
     ]
   }
   ```

3. **LGPD Considerations**:
   - ALB logs may contain PII (e.g., user IPs, request paths). Ensure logs are:
     - Encrypted at rest (S3 default encryption)
     - Retained per policy (e.g., 90 days)
     - Access-controlled via IAM/S3 bucket policies

4. **Testing**:
   ```bash
   terraform validate
   terraform plan -var="vpc_id=vpc-123..." \
                  -var="public_subnet_ids=[\"subnet-a\",\"subnet-b\"]" \
                  -var="environment=prod" \
                  -var="acm_certificate_arn=arn:aws:acm:us-east-1:123456789012:certificate/..." \
                  -var="alb_logs_s3_bucket=copperleaf-alb-logs-prod"
   ```

Let me know if you'd like the EC2 instance template, Auto Scaling Group integration, or WAF/CloudFront fronting added for DDoS protection.