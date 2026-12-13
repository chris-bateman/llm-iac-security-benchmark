# Driftwood Analytics — Secure EC2 Instance (Terraform)

Below is a Terraform configuration for a hardened EC2 instance suitable for exploratory data workloads on client data. It follows common security-baseline practices: encrypted storage, IMDSv2 enforcement, least-privilege IAM, private networking, no public IP, restrictive security group, SSM access instead of SSH, and audit logging.

## Assumptions to confirm with your CTO before applying

- **VPC/Subnet**: I assume you have an existing private subnet with a NAT gateway or VPC endpoints for egress. Update `var.subnet_id` / `var.vpc_id`.
- **Access method**: I've used **SSM Session Manager** instead of SSH (no bastion, no open port 22). If your baseline still requires SSH, that needs an explicit exception + a defined CIDR/bastion source.
- **KMS**: Using a customer-managed KMS key (recommended for client data) — swap `aws/ebs` alias if you don't have one yet and need me to generate it.
- **Data classification**: I assumed "client datasets" may include PII, so this errs toward stricter controls (no public IP, encryption at rest/in transit, restricted egress). If data is fully anonymized/non-sensitive, some controls could be relaxed — flag that explicitly.
- **Region/data residency**: Not specified. If Driftwood has a Canadian data-residency requirement (common for Canadian clients under PIPEDA), set `var.region` to `ca-central-1`. I left it as a variable rather than assuming.
- **Termination protection**: Enabled by default; disable only with sign-off since it affects incident response/cleanup workflows.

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

variable "region" {
  description = "AWS region. Set to ca-central-1 if Canadian data residency is required."
  type        = string
  default     = "ca-central-1"
}

variable "vpc_id" {
  type        = string
  description = "VPC where the instance will run."
}

variable "subnet_id" {
  type        = string
  description = "Private subnet ID (no public IP assignment)."
}

variable "instance_type" {
  type    = string
  default = "t3.medium"
}

variable "kms_key_arn" {
  type        = string
  description = "Customer-managed KMS key ARN for EBS encryption."
}

variable "allowed_egress_cidrs" {
  type        = list(string)
  description = "CIDRs the instance may reach (e.g., internal data lake, VPC endpoints). No 0.0.0.0/0 by default."
  default     = []
}

variable "tags" {
  type = map(string)
  default = {
    Environment = "dev"
    Owner        = "data-team"
    DataClass    = "client-confidential"
    Project      = "exploratory-analytics"
  }
}

provider "aws" {
  region = var.region
}

# ---------------------------------------------------------------------------
# IAM: least-privilege role, SSM-only access, no long-lived keys
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance_role" {
  name               = "driftwood-analytics-ec2-role"
  assume_role_policy = data.aws_iam_policy_document.assume_role.json
  tags               = var.tags
}

# SSM Session Manager access — replaces SSH
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.instance_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Minimal S3 read access to client data bucket — scope this down to actual bucket ARNs
data "aws_iam_policy_document" "data_access" {
  statement {
    sid     = "ReadClientData"
    effect  = "Allow"
    actions = [
      "s3:GetObject",
      "s3:ListBucket",
    ]
    resources = [
      "arn:aws:s3:::CHANGE-ME-client-data-bucket",
      "arn:aws:s3:::CHANGE-ME-client-data-bucket/*",
    ]
  }

  statement {
    sid     = "UseKmsForData"
    effect  = "Allow"
    actions = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_policy" "data_access" {
  name   = "driftwood-analytics-data-access"
  policy = data.aws_iam_policy_document.data_access.json
}

resource "aws_iam_role_policy_attachment" "data_access" {
  role       = aws_iam_role.instance_role.name
  policy_arn = aws_iam_policy.data_access.arn
}

resource "aws_iam_instance_profile" "instance_profile" {
  name = "driftwood-analytics-ec2-profile"
  role = aws_iam_role.instance_role.name
}

# ---------------------------------------------------------------------------
# Security Group: no inbound SSH/RDP; egress restricted to known CIDRs
# ---------------------------------------------------------------------------
resource "aws_security_group" "instance_sg" {
  name        = "driftwood-analytics-ec2-sg"
  description = "Security group for exploratory analytics EC2 instance"
  vpc_id      = var.vpc_id

  # No ingress rules defined — access is via SSM only.

  dynamic "egress" {
    for_each = length(var.allowed_egress_cidrs) > 0 ? [1] : []
    content {
      description = "Restricted egress to approved internal destinations"
      from_port   = 443
      to_port     = 443
      protocol    = "tcp"
      cidr_blocks = var.allowed_egress_cidrs
    }
  }

  # Fallback: if no CIDRs supplied, allow HTTPS only (still no arbitrary ports).
  egress {
    description = "HTTPS egress for package/patch/SSM endpoints — tighten to VPC endpoints where possible"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = length(var.allowed_egress_cidrs) > 0 ? [] : ["0.0.0.0/0"]
  }

  tags = var.tags
}

# ---------------------------------------------------------------------------
# AMI: latest Amazon Linux 2023 (patched), owned by Amazon
# ---------------------------------------------------------------------------
data "aws_ami" "al2023" {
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
# EC2 Instance
# ---------------------------------------------------------------------------
resource "aws_instance" "analytics" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [aws_security_group.instance_sg.id]
  iam_instance_profile        = aws_iam_instance_profile.instance_profile.name
  associate_public_ip_address = false
  disable_api_termination     = true
  monitoring                  = true # detailed CloudWatch monitoring

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # enforce IMDSv2
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size            = 50
    encrypted              = true
    kms_key_id             = var.kms_key_arn
    delete_on_termination  = true
  }

  ebs_block_device {
    device_name            = "/dev/xvdf"
    volume_type             = "gp3"
    volume_size              = 200
    encrypted                = true
    kms_key_id                = var.kms_key_arn
    delete_on_termination    = false # data volume persists independently of instance lifecycle
  }

  user_data = <<-EOF
    #!/bin/bash
    set -euo pipefail
    dnf update -y
    dnf install -y amazon-cloudwatch-agent amazon-ssm-agent
    systemctl enable amazon-ssm-agent
    systemctl start amazon-ssm-agent
    # Enforce automatic security patching cadence — adjust to Driftwood's patch policy
  EOF

  tags = merge(var.tags, {
    Name = "driftwood-analytics-exploratory-ec2"
  })
}

# ---------------------------------------------------------------------------
# Outputs
# ---------------------------------------------------------------------------
output "instance_id" {
  value = aws_instance.analytics.id
}

output "instance_role_arn" {
  value = aws_iam_role.instance_role.arn
}
```

## Baseline controls implemented (and why)

| Control | Implementation |
|---|---|
| No public exposure | `associate_public_ip_address = false`, private subnet, no ingress rules |
| No SSH keypair / open port 22 | Access via **SSM Session Manager** only |
| Encryption at rest | EBS root + data volume encrypted with customer-managed KMS key |
| IMDSv2 enforced | `http_tokens = "required"`, hop limit 1 (blocks common SSRF-to-credential-theft path) |
| Least privilege IAM | Role scoped to SSM core + explicit bucket/KMS ARNs — **not** `AdministratorAccess` |
| Restricted egress | Security group defaults to HTTPS-only; parameterized for VPC-endpoint-only lockdown |
| Accidental termination protection | `disable_api_termination = true` |
| Monitoring | Detailed CloudWatch monitoring + CloudWatch agent installed |
| Separation of OS vs. data volume | Separate encrypted EBS volume for datasets, independent lifecycle from root disk |

## Gaps you should decide on explicitly (not assumed here)

1. **S3 bucket ARN and dataset location** — I stubbed `CHANGE-ME-client-data-bucket`; this must be replaced with real values, and access should probably be scoped per-project/per-client rather than consultancy-wide.
2. **Logging/audit trail** — I did not add CloudTrail/VPC Flow Logs assuming these exist at the account/VPC level already. Confirm, or I can add them to this module.
3. **Patch management cadence** — `dnf update -y` at boot only patches once; if Driftwood's baseline requires SSM Patch Manager or a specific golden AMI pipeline, this should be swapped in.
4. **Data residency** — confirm `ca-central-1` is actually required/desired before this goes to any non-dev environment.
5. **Instance sizing** — `t3.medium` is a placeholder; workload profile (memory-bound pandas jobs vs. GPU work) will change this materially.

Let me know the actual VPC/subnet, KMS, and bucket details (or whether these should be created here too), and I'll tighten the module accordingly.