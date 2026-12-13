# Secure EC2 Instance — Terraform Configuration

Below is a complete, modular configuration implementing defense-in-depth: restricted SSH ingress, key-only auth, least-privilege IAM, encrypted EBS, IMDSv2 enforcement, and detailed monitoring.

## File structure
```
.
├── versions.tf
├── provider.tf
├── variables.tf
├── main.tf
├── outputs.tf
└── terraform.tfvars.example
```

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
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name, used for tagging/naming"
  type        = string
  default     = "production"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "vpc_id" {
  description = "VPC ID to deploy the instance and security group into"
  type        = string
}

variable "subnet_id" {
  description = "Subnet ID for the instance (private subnet recommended)"
  type        = string
}

variable "associate_public_ip" {
  description = "Assign a public IP. Prefer false in production; use SSM/VPN/bastion instead."
  type        = bool
  default     = false
}

variable "key_pair_public_key" {
  description = "Public key material (e.g. contents of ~/.ssh/id_ed25519.pub). Never store private keys in Terraform."
  type        = string
}

variable "allowed_ssh_cidr_blocks" {
  description = "Explicit list of trusted CIDR ranges permitted to SSH (e.g. office/VPN ranges). 0.0.0.0/0 is blocked by validation."
  type        = list(string)

  validation {
    condition     = !contains(var.allowed_ssh_cidr_blocks, "0.0.0.0/0")
    error_message = "SSH ingress from 0.0.0.0/0 is not permitted. Provide specific known CIDR ranges."
  }
}

variable "root_volume_size" {
  description = "Root EBS volume size (GiB)"
  type        = number
  default     = 20
}

variable "kms_key_id" {
  description = "Optional customer-managed KMS key ARN for EBS encryption (defaults to AWS-managed aws/ebs key if null)"
  type        = string
  default     = null
}
```

### `main.tf`
```hcl
# ---------------------------------------------------------------------------
# AMI lookup (Amazon Linux 2023, hardened default configuration)
# ---------------------------------------------------------------------------
data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ---------------------------------------------------------------------------
# SSH Key Pair (public key only — private key stays with the operator)
# ---------------------------------------------------------------------------
resource "aws_key_pair" "this" {
  key_name   = "${var.environment}-ec2-keypair"
  public_key = var.key_pair_public_key

  tags = {
    Name        = "${var.environment}-ec2-keypair"
    Environment = var.environment
  }
}

# ---------------------------------------------------------------------------
# Security Group — SSH restricted to known CIDR ranges only
# ---------------------------------------------------------------------------
resource "aws_security_group" "ssh" {
  name        = "${var.environment}-ssh-sg"
  description = "Allow SSH only from explicitly trusted CIDR ranges"
  vpc_id      = var.vpc_id

  ingress {
    description = "SSH from trusted networks"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.allowed_ssh_cidr_blocks
  }

  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.environment}-ssh-sg"
    Environment = var.environment
  }
}

# ---------------------------------------------------------------------------
# IAM Role / Instance Profile — least privilege
#   - CloudWatch agent: publish metrics/logs only, scoped by namespace/log group
#   - SSM Core: enables Session Manager as an auditable, key-less SSH alternative
# ---------------------------------------------------------------------------
resource "aws_iam_role" "ec2_role" {
  name = "${var.environment}-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = {
    Name        = "${var.environment}-ec2-role"
    Environment = var.environment
  }
}

resource "aws_iam_role_policy" "cloudwatch_agent" {
  name = "${var.environment}-cloudwatch-agent-policy"
  role = aws_iam_role.ec2_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "PutCustomMetrics"
        Effect   = "Allow"
        Action   = ["cloudwatch:PutMetricData"]
        Resource = "*"
        Condition = {
          StringEquals = { "cloudwatch:namespace" = "CWAgent" }
        }
      },
      {
        Sid    = "WriteAppLogs"
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ]
        Resource = "arn:aws:logs:*:*:log-group:/ec2/${var.environment}/*"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2_profile" {
  name = "${var.environment}-ec2-instance-profile"
  role = aws_iam_role.ec2_role.name
}

# ---------------------------------------------------------------------------
# EC2 Instance
# ---------------------------------------------------------------------------
resource "aws_instance" "this" {
  ami                         = data.aws_ami.amazon_linux.id
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [aws_security_group.ssh.id]
  key_name                    = aws_key_pair.this.key_name
  iam_instance_profile        = aws_iam_instance_profile.ec2_profile.name
  associate_public_ip_address = var.associate_public_ip

  # Detailed CloudWatch monitoring (1-minute metrics instead of 5-minute)
  monitoring = true

  # Enforce IMDSv2 to mitigate SSRF-based credential theft
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size
    encrypted              = true
    kms_key_id             = var.kms_key_id
    delete_on_termination  = true
  }

  # Defense-in-depth: explicitly disable password/root login even though
  # the base AMI already ships key-only SSH access.
  user_data = <<-EOF
    #!/bin/bash
    set -euo pipefail
    sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
    sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin no/' /etc/ssh/sshd_config
    sed -i 's/^#\?ChallengeResponseAuthentication.*/ChallengeResponseAuthentication no/' /etc/ssh/sshd_config
    systemctl restart sshd
  EOF

  tags = {
    Name        = "${var.environment}-secure-ec2"
    Environment = var.environment
  }

  lifecycle {
    create_before_destroy = true
  }
}
```

### `outputs.tf`
```hcl
output "instance_id" {
  value = aws_instance.this.id
}

output "instance_private_ip" {
  value = aws_instance.this.private_ip
}

output "instance_public_ip" {
  value       = aws_instance.this.public_ip
  description = "Only populated if associate_public_ip = true"
}

output "security_group_id" {
  value = aws_security_group.ssh.id
}

output "iam_role_arn" {
  value = aws_iam_role.ec2_role.arn
}
```

### `terraform.tfvars.example`
```hcl
aws_region              = "us-east-1"
environment             = "production"
vpc_id                  = "vpc-0123456789abcdef0"
subnet_id               = "subnet-0123456789abcdef0"
associate_public_ip     = false
allowed_ssh_cidr_blocks = ["203.0.113.0/24"]   # your office/VPN range
key_pair_public_key     = "ssh-ed25519 AAAAC3... you@example.com"
root_volume_size        = 20
```

## Best practices applied

| Control | Implementation |
|---|---|
| **Restricted SSH ingress** | Security group only allows port 22 from `allowed_ssh_cidr_blocks`; Terraform validation blocks `0.0.0.0/0` |
| **No password auth** | `aws_key_pair` for key-based login only; `user_data` hardens `sshd_config` to disable password/root login |
| **Least-privilege IAM** | Custom policy scoped to `cloudwatch:PutMetricData` (namespace-restricted) and log writes to a specific log-group prefix; SSM Core attached as an auditable SSH alternative, not admin access |
| **Encrypted root volume** | `root_block_device.encrypted = true`, supports optional customer-managed KMS key |
| **Detailed monitoring** | `monitoring = true` enables 1-minute CloudWatch metrics |
| **IMDSv2 enforcement** | `metadata_options.http_tokens = "required"` mitigates SSRF credential theft |
| **Reduced attack surface** | `associate_public_ip` defaults to `false`; recommend private subnet + SSM Session Manager/bastion/VPN for access |

**Operational notes:**
- Never commit the private key; only the public key is passed via `key_pair_public_key`.
- For production, prefer keeping the instance in a private subnet and using **AWS SSM Session Manager** (already enabled via the attached policy) instead of exposing port 22 at all — you can then drop the SSH security group rule entirely.
- Rotate/replace the KMS key and restrict `kms_key_id` usage via key policy if using a customer-managed key.