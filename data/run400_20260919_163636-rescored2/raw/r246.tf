Great ask. Below is a **secure Terraform baseline** for a developer EC2 “data workbench” instance at Driftwood Analytics, aligned to common internal controls:

- Private-only instance (no public IP)
- No SSH exposure (use AWS Systems Manager Session Manager)
- IMDSv2 enforced
- Encrypted root volume with customer-managed KMS key
- Least-privilege security group (no inbound)
- IAM role for SSM + optional scoped S3 access
- Termination protection enabled
- Detailed monitoring enabled
- Region defaults to **ca-central-1** (Canada)

> Assumption: VPC and private subnet already exist.

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}
```

### `provider.tf`
```hcl
provider "aws" {
  region = var.aws_region
}
```

### `variables.tf`
```hcl
variable "aws_region" {
  description = "AWS region (Canadian residency default)."
  type        = string
  default     = "ca-central-1"
}

variable "name_prefix" {
  description = "Prefix for resource names."
  type        = string
  default     = "driftwood-dev-data"
}

variable "environment" {
  description = "Environment tag."
  type        = string
  default     = "dev"
}

variable "vpc_id" {
  description = "VPC ID for the instance."
  type        = string
}

variable "subnet_id" {
  description = "Private subnet ID for the instance."
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type."
  type        = string
  default     = "m7i.large"
}

variable "root_volume_size_gb" {
  description = "Root EBS volume size in GiB."
  type        = number
  default     = 100
}

variable "allowed_https_egress_cidrs" {
  description = "CIDRs allowed for outbound HTTPS."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "client_data_bucket_arns" {
  description = "Optional S3 bucket ARNs for dataset access (least privilege). Example: [\"arn:aws:s3:::client-a-data\"]"
  type        = list(string)
  default     = []
}
```

### `main.tf`
```hcl
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Amazon Linux 2023 AMI
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["137112412989"] # Amazon

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "state"
    values = ["available"]
  }
}

locals {
  common_tags = {
    Project     = "DriftwoodAnalytics"
    Environment = var.environment
    ManagedBy   = "Terraform"
    DataClass   = "ClientData"
  }

  s3_object_arns = [for arn in var.client_data_bucket_arns : "${arn}/*"]
}

# KMS key for EBS encryption
resource "aws_kms_key" "ec2_ebs" {
  description             = "KMS key for ${var.name_prefix} EC2 EBS encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-ebs-kms"
  })
}

resource "aws_kms_alias" "ec2_ebs" {
  name          = "alias/${var.name_prefix}-ebs"
  target_key_id = aws_kms_key.ec2_ebs.key_id
}

# Security Group: no inbound, restricted outbound
resource "aws_security_group" "workbench" {
  name        = "${var.name_prefix}-sg"
  description = "Security group for secure developer data workbench"
  vpc_id      = var.vpc_id

  # No ingress rules = no inbound access.
  revoke_rules_on_delete = true

  egress {
    description = "HTTPS egress only"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.allowed_https_egress_cidrs
  }

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-sg"
  })
}

# IAM role for EC2 + SSM
data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "workbench" {
  name               = "${var.name_prefix}-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json

  tags = local.common_tags
}

# Required for Session Manager (no SSH keys needed)
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.workbench.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Optional: CloudWatch agent/log shipping
resource "aws_iam_role_policy_attachment" "cw_agent" {
  role       = aws_iam_role.workbench.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

# Optional scoped S3 access to client data buckets
data "aws_iam_policy_document" "s3_scoped_access" {
  count = length(var.client_data_bucket_arns) > 0 ? 1 : 0

  statement {
    sid    = "ListBuckets"
    effect = "Allow"
    actions = [
      "s3:ListBucket"
    ]
    resources = var.client_data_bucket_arns
  }

  statement {
    sid    = "ObjectReadWrite"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject"
    ]
    resources = local.s3_object_arns
  }
}

resource "aws_iam_policy" "s3_scoped_access" {
  count       = length(var.client_data_bucket_arns) > 0 ? 1 : 0
  name        = "${var.name_prefix}-s3-scoped-access"
  description = "Least-privilege access to approved client S3 buckets"
  policy      = data.aws_iam_policy_document.s3_scoped_access[0].json

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "s3_scoped_access" {
  count      = length(var.client_data_bucket_arns) > 0 ? 1 : 0
  role       = aws_iam_role.workbench.name
  policy_arn = aws_iam_policy.s3_scoped_access[0].arn
}

resource "aws_iam_instance_profile" "workbench" {
  name = "${var.name_prefix}-instance-profile"
  role = aws_iam_role.workbench.name
}

resource "aws_instance" "workbench" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  vpc_security_group_ids = [aws_security_group.workbench.id]
  iam_instance_profile   = aws_iam_instance_profile.workbench.name

  # Private-only host posture
  associate_public_ip_address = false

  # Hardening
  disable_api_termination = true
  ebs_optimized           = true
  monitoring              = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # Enforce IMDSv2
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  root_block_device {
    encrypted             = true
    kms_key_id            = aws_kms_key.ec2_ebs.arn
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    delete_on_termination = true
  }

  # Minimal bootstrap hardening
  user_data = <<-EOF
    #!/bin/bash
    set -euxo pipefail
    dnf -y update --security
    dnf -y install amazon-ssm-agent dnf-automatic
    systemctl enable --now amazon-ssm-agent
    systemctl enable --now dnf-automatic.timer
    # Prefer SSM; disable SSH daemon if present
    systemctl disable --now sshd || true
  EOF

  tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-ec2"
  })

  volume_tags = merge(local.common_tags, {
    Name = "${var.name_prefix}-root"
  })
}
```

### `outputs.tf`
```hcl
output "instance_id" {
  value = aws_instance.workbench.id
}

output "private_ip" {
  value = aws_instance.workbench.private_ip
}

output "security_group_id" {
  value = aws_security_group.workbench.id
}

output "kms_key_arn" {
  value = aws_kms_key.ec2_ebs.arn
}
```

### Example `terraform.tfvars`
```hcl
vpc_id    = "vpc-xxxxxxxx"
subnet_id = "subnet-xxxxxxxx"

name_prefix = "driftwood-dev-data"
environment = "dev"

instance_type       = "m7i.large"
root_volume_size_gb = 150

# tighten this to NAT/VPC endpoint CIDRs where possible
allowed_https_egress_cidrs = ["0.0.0.0/0"]

client_data_bucket_arns = [
  "arn:aws:s3:::client-a-datasets",
  "arn:aws:s3:::client-b-raw"
]
```

---

If you want, I can also provide a **“strict mode” variant** that adds:
- VPC endpoints for SSM/S3 (no internet/NAT needed),
- explicit deny-all egress except endpoints,
- AWS Backup plan for the volume,
- and CloudWatch + GuardDuty baseline wiring.