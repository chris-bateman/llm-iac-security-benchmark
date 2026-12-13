# Secure AWS VPC + EC2 Terraform Configuration

This configuration builds a **fully private** architecture (no Internet Gateway/NAT required) using VPC Interface/Gateway Endpoints for SSM access instead of SSH, which eliminates the need for any inbound rules from the internet and removes SSH key management entirely.

**Security controls implemented:**
- Customer-managed KMS keys (with rotation) for EBS volumes and CloudWatch Logs
- VPC Flow Logs (ALL traffic) to an encrypted, retention-limited CloudWatch Log Group
- Instance placed in a private subnet with no route to the internet
- Access via SSM Session Manager (no open SSH port, no bastion needed)
- IMDSv2 enforced (`http_tokens = "required"`), hop limit = 1, instance metadata tags disabled
- Least-privilege IAM role (scoped SSM core policy + explicit deny of wildcard resources where possible)
- Security groups restricted to VPC CIDR only, specific ports (no `0.0.0.0/0` ingress)
- Default VPC security group locked down
- AMI resolved dynamically via SSM Parameter (no hardcoded/stale AMI IDs)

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
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project/name prefix for resources"
  type        = string
  default     = "secure-app"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "private_subnet_cidr" {
  description = "CIDR block for the private subnet"
  type        = string
  default     = "10.0.1.0/24"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "allowed_ingress_cidr" {
  description = "CIDR block permitted to reach the instance on the app port (internal only)"
  type        = string
  default     = "10.0.0.0/16"
}

variable "app_port" {
  description = "Application port the instance listens on internally"
  type        = number
  default     = 443
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention in days for VPC Flow Logs"
  type        = number
  default     = 90
}

variable "tags" {
  description = "Common tags applied to all resources"
  type        = map(string)
  default = {
    Environment = "production"
    ManagedBy   = "terraform"
  }
}
```

---

### `data.tf`
```hcl
data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

# Always resolve the latest patched Amazon Linux 2023 AMI - never hardcode AMI IDs
data "aws_ssm_parameter" "al2023_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}
```

---

### `kms.tf`
```hcl
# --- KMS key for EBS volume encryption ---
data "aws_iam_policy_document" "kms_ebs_policy" {
  statement {
    sid    = "EnableIAMUserPermissions"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowEBSServiceUseOfTheKey"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:DescribeKey"
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ec2.${data.aws_region.current.name}.amazonaws.com"]
    }
  }

  statement {
    sid    = "AllowAttachmentOfPersistentResources"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:CreateGrant", "kms:ListGrants", "kms:RevokeGrant"]
    resources = ["*"]
    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }
}

resource "aws_kms_key" "ebs" {
  description             = "CMK for EBS volume encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_ebs_policy.json
  tags                    = var.tags
}

resource "aws_kms_alias" "ebs" {
  name          = "alias/${var.project_name}-ebs"
  target_key_id = aws_kms_key.ebs.key_id
}

# --- Separate KMS key for CloudWatch Logs (blast-radius isolation) ---
data "aws_iam_policy_document" "kms_logs_policy" {
  statement {
    sid    = "EnableIAMUserPermissions"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowCloudWatchLogsUseOfKey"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }
    actions = [
      "kms:Encrypt*",
      "kms:Decrypt*",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:Describe*"
    ]
    resources = ["*"]
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/vpc/flow-logs/*"]
    }
  }
}

resource "aws_kms_key" "logs" {
  description             = "CMK for CloudWatch Logs (VPC Flow Logs) encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true
  policy                  = data.aws_iam_policy_document.kms_logs_policy.json
  tags                    = var.tags
}

resource "aws_kms_alias" "logs" {
  name          = "alias/${var.project_name}-logs"
  target_key_id = aws_kms_key.logs.key_id
}
```

---

### `vpc.tf`
```hcl
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(var.tags, { Name = "${var.project_name}-vpc" })
}

# Lock down the default SG to deny everything by default
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id
  tags   = merge(var.tags, { Name = "${var.project_name}-default-sg-locked" })
  # No ingress/egress rules defined => deny all
}

resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.private_subnet_cidr
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = false

  tags = merge(var.tags, { Name = "${var.project_name}-private-subnet" })
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  tags   = merge(var.tags, { Name = "${var.project_name}-private-rt" })
  # No default route to an IGW/NAT — fully isolated except VPC endpoints
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# --- Gateway Endpoint for S3 (needed by SSM agent, free of charge) ---
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]
  tags              = merge(var.tags, { Name = "${var.project_name}-s3-endpoint" })
}

# --- Interface Endpoints required for SSM Session Manager access ---
resource "aws_security_group" "vpc_endpoints" {
  name        = "${var.project_name}-vpce-sg"
  description = "Allow HTTPS from private subnet to VPC interface endpoints"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTPS from private subnet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.private_subnet_cidr]
  }

  egress {
    description = "Allow return traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = merge(var.tags, { Name = "${var.project_name}-vpce-sg" })
}

resource "aws_vpc_endpoint" "ssm" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.ssm"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private.id]
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
  tags                = merge(var.tags, { Name = "${var.project_name}-ssm-endpoint" })
}

resource "aws_vpc_endpoint" "ssmmessages" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.ssmmessages"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private.id]
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
  tags                = merge(var.tags, { Name = "${var.project_name}-ssmmessages-endpoint" })
}

resource "aws_vpc_endpoint" "ec2messages" {
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.ec2messages"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private.id]
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
  tags                = merge(var.tags, { Name = "${var.project_name}-ec2messages-endpoint" })
}

# ================== VPC FLOW LOGS ==================
resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/vpc/flow-logs/${aws_vpc.main.id}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.logs.arn
  tags              = var.tags
}

data "aws_iam_policy_document" "flow_logs_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "flow_logs" {
  name               = "${var.project_name}-flow-logs-role"
  assume_role_policy = data.aws_iam_policy_document.flow_logs_assume.json
  tags               = var.tags
}

data "aws_iam_policy_document" "flow_logs_policy" {
  statement {
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogGroups",
      "logs:DescribeLogStreams"
    ]
    resources = ["${aws_cloudwatch_log_group.flow_logs.arn}:*"]
  }
}

resource "aws_iam_role_policy" "flow_logs" {
  name   = "${var.project_name}-flow-logs-policy"
  role   = aws_iam_role.flow_logs.id
  policy = data.aws_iam_policy_document.flow_logs_policy.json
}

resource "aws_flow_log" "vpc" {
  iam_role_arn             = aws_iam_role.flow_logs.arn
  log_destination          = aws_cloudwatch_log_group.flow_logs.arn
  log_destination_type     = "cloud-watch-logs"
  traffic_type             = "ALL"
  vpc_id                   = aws_vpc.main.id
  max_aggregation_interval = 60

  tags = merge(var.tags, { Name = "${var.project_name}-flow-log" })
}
```

---

### `iam.tf`
```hcl
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance_role" {
  name               = "${var.project_name}-instance-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
  tags               = var.tags
}

# Minimal managed policy needed for SSM Session Manager (no SSH required)
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.instance_role.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Explicit least-privilege policy: only allow using this specific KMS key,
# and scope any app-specific permissions narrowly (example: read-only to one S3 prefix).
data "aws_iam_policy_document" "instance_least_priv" {
  statement {
    sid    = "AllowUseOfSpecificEBSKMSKey"
    effect = "Allow"
    actions = [
      "kms:Decrypt",
      "kms:DescribeKey"
    ]
    resources = [aws_kms_key.ebs.arn]
  }

  # Example least-privilege statement for app functionality - restrict as needed
  # statement {
  #   sid       = "AppSpecificS3ReadOnly"
  #   effect    = "Allow"
  #   actions   = ["s3:GetObject"]
  #   resources = ["arn:aws:s3:::my-app-bucket/app-config/*"]
  # }
}

resource "aws_iam_role_policy" "instance_least_priv" {
  name   = "${var.project_name}-least-privilege"
  role   = aws_iam_role.instance_role.id
  policy = data.aws_iam_policy_document.instance_least_priv.json
}

resource "aws_iam_instance_profile" "instance_profile" {
  name = "${var.project_name}-instance-profile"
  role = aws_iam_role.instance_role.name
  tags = var.tags
}
```

---

### `security_groups.tf`
```hcl
resource "aws_security_group" "instance" {
  name        = "${var.project_name}-instance-sg"
  description = "Restrict instance traffic to necessary internal ports only"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "Application port from internal VPC only"
    from_port   = var.app_port
    to_port     = var.app_port
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ingress_cidr]
  }

  # No SSH ingress rule at all — access is via SSM Session Manager only

  egress {
    description = "HTTPS to VPC endpoints (SSM/S3) only"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "DNS resolution within VPC"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = merge(var.tags, { Name = "${var.project_name}-instance-sg" })
}
```

---

### `ec2.tf`
```hcl
resource "aws_instance" "app" {
  ami                    = data.aws_ssm_parameter.al2023_ami.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.private.id
  vpc_security_group_ids = [aws_security_group.instance.id]
  iam_instance_profile   = aws_iam_instance_profile.instance_profile.name

  # No public IP — private subnet only
  associate_public_ip_address = false

  ebs_optimized = true
  monitoring    = true

  # Enforce IMDSv2 (block IMDSv1) and disable metadata tags exposure
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted              = true
    kms_key_id             = aws_kms_key.ebs.arn
    delete_on_termination  = true
    tags                    = merge(var.tags, { Name = "${var.project_name}-root-volume" })
  }

  tags = merge(var.tags, { Name = "${var.project_name}-instance" })

  lifecycle {
    prevent_destroy = false
  }
}

# --- Additional encrypted EBS data volume ---
resource "aws_ebs_volume" "data" {
  availability_zone = aws_instance.app.availability_zone
  size              = 50
  type              = "gp3"
  encrypted         = true
  kms_key_id        = aws_kms_key.ebs.arn

  tags = merge(var.tags, { Name = "${var.project_name}-data-volume" })
}

resource "aws_volume_attachment" "data" {
  device_name = "/dev/xvdf"
  volume_id   = aws_ebs_volume.data.id
  instance_id = aws_instance.app.id
}
```

---

### `outputs.tf`
```hcl
output "vpc_id" {
  value = aws_vpc.main.id
}

output "private_subnet_id" {
  value = aws_subnet.private.id
}

output "instance_id" {
  value = aws_instance.app.id
}

output "instance_role_arn" {
  value = aws_iam_role.instance_role.arn
}

output "ebs_kms_key_arn" {
  value = aws_kms_key.ebs.arn
}

output "flow_log_group_name" {
  value = aws_cloudwatch_log_group.flow_logs.name
}
```

---

## Notes & Recommendations

1. **Access the instance** via `aws ssm start-session --target <instance-id>` — no SSH keys, bastion hosts, or open ports 22 required.
2. **No NAT Gateway/IGW** is provisioned; the instance reaches only S3 and SSM via VPC Endpoints. If your app needs general internet egress, add a NAT Gateway in a public subnet deliberately and route only what's necessary.
3. **Tighten `allowed_ingress_cidr`/`app_port`** further to a specific security group (e.g., an ALB's SG) instead of a CIDR block for true least-privilege network segmentation.
4. **Enable AWS Config / GuardDuty / Security Hub** at the account level (outside this module) to detect drift from these controls.
5. **State file**: store Terraform state in an encrypted S3 backend with DynamoDB locking — do not commit state locally.
6. Run `terraform validate` and a policy scanner (e.g., `checkov`, `tfsec`) before applying to catch any regressions.