Below is a production-ready, modular Terraform configuration implementing an ALB → EC2 target group architecture with the requested security controls:

- TLS termination at the ALB using ACM
- Automatic HTTP → HTTPS redirect (no plaintext listener forwarding)
- ALB access logs delivered to a private, encrypted S3 bucket
- ALB security group: **inbound 443 only**
- EC2 security group: **inbound only from the ALB security group**
- IMDSv2 enforced, encrypted EBS volumes, no public IPs on instances, modern TLS policy

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}
```

---

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project/name prefix for resources"
  type        = string
  default     = "secure-alb"
}

variable "vpc_id" {
  description = "VPC ID to deploy into"
  type        = string
}

variable "public_subnet_ids" {
  description = "Public subnets for the ALB (must span >=2 AZs)"
  type        = list(string)
}

variable "private_subnet_ids" {
  description = "Private subnets for EC2 instances"
  type        = list(string)
}

variable "app_port" {
  description = "Port the application listens on (backend, inside VPC)"
  type        = number
  default     = 80
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "asg_min_size" {
  type    = number
  default = 2
}

variable "asg_max_size" {
  type    = number
  default = 4
}

variable "asg_desired_capacity" {
  type    = number
  default = 2
}

# ---- Certificate handling ----
# Provide an existing ACM cert ARN, OR set create_certificate=true and supply domain/zone
variable "create_certificate" {
  type    = bool
  default = false
}

variable "existing_certificate_arn" {
  type    = string
  default = ""
}

variable "domain_name" {
  type    = string
  default = ""
}

variable "route53_zone_id" {
  type    = string
  default = ""
}

# ---- ALB access restriction ----
variable "allowed_ingress_cidrs" {
  description = "CIDRs allowed to reach the ALB on 443 (restrict from 0.0.0.0/0 where possible)"
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "tags" {
  type    = map(string)
  default = {}
}
```

---

### `acm.tf`
```hcl
# Optional: create + DNS-validate a certificate. Otherwise use an existing ARN.
resource "aws_acm_certificate" "this" {
  count             = var.create_certificate ? 1 : 0
  domain_name       = var.domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = var.tags
}

resource "aws_route53_record" "cert_validation" {
  for_each = var.create_certificate ? {
    for dvo in aws_acm_certificate.this[0].domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      type   = dvo.resource_record_type
      record = dvo.resource_record_value
    }
  } : {}

  zone_id = var.route53_zone_id
  name    = each.value.name
  type    = each.value.type
  records = [each.value.record]
  ttl     = 60
}

resource "aws_acm_certificate_validation" "this" {
  count                   = var.create_certificate ? 1 : 0
  certificate_arn         = aws_acm_certificate.this[0].arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}

locals {
  certificate_arn = var.create_certificate ? aws_acm_certificate_validation.this[0].certificate_arn : var.existing_certificate_arn
}
```

---

### `s3_logs.tf`
```hcl
data "aws_elb_service_account" "main" {}
data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "alb_logs" {
  bucket = "${var.project}-alb-access-logs-${data.aws_caller_identity.current.account_id}"

  tags = var.tags
}

resource "aws_s3_bucket_public_access_block" "alb_logs" {
  bucket                  = aws_s3_bucket.alb_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    id     = "expire-old-logs"
    status = "Enabled"
    expiration {
      days = 90
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

data "aws_iam_policy_document" "alb_logs" {
  # Legacy ELB account-based delivery (still required in some regions)
  statement {
    sid    = "ELBAccountWrite"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = [data.aws_elb_service_account.main.arn]
    }
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.alb_logs.arn}/*"]
  }

  # Modern log delivery service principal
  statement {
    sid    = "AWSLogDeliveryWrite"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.alb_logs.arn}/*"]
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
  }

  statement {
    sid    = "AWSLogDeliveryAclCheck"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.alb_logs.arn]
  }

  # Deny insecure transport
  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.alb_logs.arn, "${aws_s3_bucket.alb_logs.arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  policy = data.aws_iam_policy_document.alb_logs.json
}
```

---

### `security_groups.tf`
```hcl
# ALB SG: only 443 inbound from allowed sources
resource "aws_security_group" "alb_sg" {
  name        = "${var.project}-alb-sg"
  description = "ALB SG - allows only HTTPS inbound"
  vpc_id      = var.vpc_id

  ingress {
    description = "HTTPS from allowed clients"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.allowed_ingress_cidrs
  }

  # Restrict egress to only the backend app port toward EC2 SG (least privilege)
  egress {
    description     = "To EC2 target group on app port"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2_sg.id]
  }

  tags = merge(var.tags, { Name = "${var.project}-alb-sg" })
}

# EC2 SG: only accepts traffic from the ALB SG
resource "aws_security_group" "ec2_sg" {
  name        = "${var.project}-ec2-sg"
  description = "EC2 SG - allows traffic only from ALB security group"
  vpc_id      = var.vpc_id

  ingress {
    description     = "App traffic from ALB only"
    from_port       = var.app_port
    to_port         = var.app_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    description = "Allow outbound for updates/package installs"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, { Name = "${var.project}-ec2-sg" })
}
```

---

### `alb.tf`
```hcl
resource "aws_lb" "this" {
  name               = "${var.project}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg.id]
  subnets            = var.public_subnet_ids

  enable_deletion_protection      = true
  drop_invalid_header_fields      = true
  enable_http2                    = true
  desync_mitigation_mode          = "defensive"

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.id
    prefix  = "alb"
    enabled = true
  }

  tags = merge(var.tags, { Name = "${var.project}-alb" })

  depends_on = [aws_s3_bucket_policy.alb_logs]
}

resource "aws_lb_target_group" "this" {
  name        = "${var.project}-tg"
  port        = var.app_port
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "instance"

  health_check {
    enabled             = true
    path                = "/healthz"
    protocol            = "HTTP"
    healthy_threshold   = 3
    unhealthy_threshold = 3
    timeout             = 5
    interval            = 15
    matcher             = "200-399"
  }

  deregistration_delay = 30

  tags = var.tags
}

# HTTP listener: redirect everything to HTTPS (enforce HTTPS-only)
resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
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

# HTTPS listener: TLS termination at ALB with modern security policy
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.this.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = local.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.this.arn
  }
}
```

---

### `compute.tf`
```hcl
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }
}

resource "aws_launch_template" "this" {
  name_prefix   = "${var.project}-lt-"
  image_id      = data.aws_ami.al2023.id
  instance_type = var.instance_type

  # Enforce IMDSv2 - mitigates SSRF-based credential theft
  metadata_options {
    http_tokens                = "required"
    http_put_response_hop_limit = 1
    http_endpoint               = "enabled"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  network_interfaces {
    associate_public_ip_address = false
    security_groups             = [aws_security_group.ec2_sg.id]
  }

  monitoring {
    enabled = true
  }

  tag_specifications {
    resource_type = "instance"
    tags          = merge(var.tags, { Name = "${var.project}-instance" })
  }
}

resource "aws_autoscaling_group" "this" {
  name                = "${var.project}-asg"
  min_size            = var.asg_min_size
  max_size            = var.asg_max_size
  desired_capacity    = var.asg_desired_capacity
  vpc_zone_identifier = var.private_subnet_ids
  target_group_arns   = [aws_lb_target_group.this.arn]
  health_check_type   = "ELB"
  health_check_grace_period = 60

  launch_template {
    id      = aws_launch_template.this.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "${var.project}-instance"
    propagate_at_launch = true
  }
}
```

---

### `outputs.tf`
```hcl
output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "alb_zone_id" {
  value = aws_lb.this.zone_id
}

output "target_group_arn" {
  value = aws_lb_target_group.this.arn
}

output "alb_logs_bucket" {
  value = aws_s3_bucket.alb_logs.id
}

output "certificate_arn" {
  value = local.certificate_arn
}
```

---

### Security controls summary

| Control | Implementation |
|---|---|
| TLS termination at ALB | `aws_lb_listener.https` with ACM cert + `ELBSecurityPolicy-TLS13-1-2-2021-06` |
| HTTPS-only enforcement | Port 80 listener performs `HTTP_301` redirect to 443; no plaintext forwarding |
| ALB access logging | Encrypted, versioned, public-access-blocked S3 bucket with bucket policy scoped to ELB log delivery principals, TLS-only policy statement |
| ALB inbound restriction | Security group allows **only** 443 (configurable source CIDRs) |
| EC2 inbound restriction | EC2 SG ingress rule references `aws_security_group.alb_sg.id` only — no direct internet exposure, no public IPs |
| Least privilege egress | ALB SG egress scoped only to EC2 SG on app port |
| Instance hardening | IMDSv2 enforced, encrypted EBS (gp3, `encrypted=true`), private subnets, detailed monitoring |
| Resilience | ASG across private subnets with ELB health checks, ALB deletion protection, desync mitigation mode |

Adjust `allowed_ingress_cidrs`, subnet variables, and certificate variables to match your environment before applying (`terraform plan`).