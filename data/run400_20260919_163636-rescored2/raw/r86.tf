Here is a production-ready, security-hardened Terraform configuration tailored for **Driftwood Analytics**. 

This module adheres to Canadian data protection expectations (PIPEDA/provincial privacy laws) by strictly pinning infrastructure to the `ca-central-1` (Canada Central) region, enforcing encryption at rest via AWS KMS, disabling public IP assignment, blocking all inbound network traffic, and enforcing access exclusively via **AWS Systems Manager (SSM) Session Manager** (eliminating the need for SSH keys or open port 22).

---

### Architecture & Security Baseline Features

1. **Zero Open Inbound Ports**: No SSH/port 22 required. Developers connect securely over AWS Systems Manager.
2. **Mandatory IMDSv2**: Enforces `http_tokens = "required"` to prevent SSRF credential theft attacks.
3. **Dedicated Encryption at Rest**: Customer Managed Keys (CMK) via KMS with automatic key rotation enabled for both root and secondary scratch/data volumes.
4. **Data Residency**: Deployed strictly in `ca-central-1` (Montreal).
5. **Separation of Storage**: Root OS volume is separated from a dedicated, encrypted scratch disk (`/dev/sdb`) intended for high-throughput data processing (`gp3`).
6. **Least-Privilege IAM**: Configured with SSM execution roles and scoped-down permissions.

---

### `providers.tf`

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

  default_tags {
    tags = {
      Organization       = "Driftwood Analytics"
      Environment        = var.environment
      ManagedBy          = "Terraform"
      SecurityDataClass  = "Confidential-ClientData"
      DataResidency      = "Canada-Central"
    }
  }
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  type        = string
  default     = "ca-central-1"
  description = "AWS Region enforcing Canadian data residency."
}

variable "environment" {
  type        = string
  default     = "dev"
  description = "Deployment environment (e.g., dev, staging, prod)."
}

variable "vpc_id" {
  type        = string
  description = "Target VPC ID where the analysis instance will reside."
}

variable "private_subnet_id" {
  type        = string
  description = "Private Subnet ID (instance must NOT have a public IP)."
}

variable "instance_type" {
  type        = string
  default     = "r6i.xlarge" # Memory-optimized for in-memory data processing
  description = "EC2 instance family optimized for exploratory data analytics."
}

variable "scratch_volume_size_gb" {
  type        = number
  default     = 250
  description = "Size in GB for the dedicated client data scratch volume."
}
```

---

### `kms.tf`

```hcl
# Dedicated KMS Key for instance disk encryption
resource "aws_kms_key" "ebs_encryption" {
  description             = "Driftwood Analytics - CMK for Data Workbench EBS Encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "kms-driftwood-workbench-${var.environment}"
  }
}

resource "aws_kms_alias" "ebs_encryption_alias" {
  name          = "alias/driftwood-workbench-ebs-${var.environment}"
  target_key_id = aws_kms_key.ebs_encryption.key_id
}
```

---

### `iam.tf`

```hcl
# EC2 Service Role
resource "aws_iam_role" "workbench_role" {
  name = "role-driftwood-workbench-${var.environment}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })
}

# Attach Standard SSM Managed Policy for Secure Shell-less Access
resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.workbench_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Scoped Policy allowing KMS Usage for Volume Access
resource "aws_iam_policy" "workbench_kms_policy" {
  name        = "policy-driftwood-workbench-kms-${var.environment}"
  description = "Allows data workbench to access encrypted EBS volumes"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = [
          "Allow"
        ]
        Action = [
          "kms:Decrypt",
          "kms:DescribeKey",
          "kms:Encrypt",
          "kms:GenerateDataKey*",
          "kms:ReEncrypt*"
        ]
        Resource = aws_kms_key.ebs_encryption.arn
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "kms_attach" {
  role       = aws_iam_role.workbench_role.name
  policy_arn = aws_iam_policy.workbench_kms_policy.arn
}

# Instance Profile Resource
resource "aws_iam_instance_profile" "workbench_profile" {
  name = "profile-driftwood-workbench-${var.environment}"
  role = aws_iam_role.workbench_role.name
}
```

---

### `security_groups.tf`

```hcl
resource "aws_security_group" "workbench_sg" {
  name        = "sg-driftwood-workbench-${var.environment}"
  description = "Strict security group for data analysis instance. Inbound traffic blocked."
  vpc_id      = var.vpc_id

  # NOTE: Zero Inbound Rules. Access managed strictly through SSM Agent via outbound HTTPS.

  # Outbound Rule: Restrict strictly to HTTPS for AWS Endpoint communication and package updates
  egress {
    description      = "Allow HTTPS outbound for SSM agent, AWS APIs, and package updates"
    from_port        = 443
    to_port          = 443
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name = "sg-driftwood-workbench-${var.environment}"
  }
}
```

---

### `main.tf`

```hcl
# Fetch latest Amazon Linux 2023 AMI
data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["137112412989"] # Amazon

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Data Workbench EC2 Instance
resource "aws_instance" "data_workbench" {
  ami                  = data.aws_ami.amazon_linux_2023.id
  instance_type        = var.instance_type
  subnet_id            = var.private_subnet_id
  iam_instance_profile = aws_iam_instance_profile.workbench_profile.name

  vpc_security_group_ids      = [aws_security_group.workbench_sg.id]
  associate_public_ip_address = false
  monitoring                  = true # Enable Detailed CloudWatch Monitoring

  # ENFORCE IMDSv2 (Defends against SSRF vulnerabilities)
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # Enforce IMDSv2 Token requirement
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "enabled"
  }

  # Encrypted OS / Root Volume
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 50
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs_encryption.arn
    delete_on_termination = true

    tags = {
      Name = "vol-driftwood-workbench-root-${var.environment}"
    }
  }

  # Encrypted Dedicated Scratch Volume for Client Datasets
  ebs_block_device {
    device_name           = "/dev/sdb"
    volume_type           = "gp3"
    volume_size           = var.scratch_volume_size_gb
    iops                  = 3000
    throughput            = 125
    encrypted             = true
    kms_key_id            = aws_kms_key.ebs_encryption.arn
    delete_on_termination = true

    tags = {
      Name = "vol-driftwood-workbench-scratch-${var.environment}"
    }
  }

  user_data = <<-EOF
              #!/bin/bash
              # Mount secondary encrypted scratch volume for temporary processing
              mkfs -t xfs /dev/sdb
              mkdir -p /mnt/client_scratch
              mount /dev/sdb /mnt/client_scratch
              echo '/dev/sdb /mnt/client_scratch xfs defaults,nofail 0 2' >> /etc/fstab
              chmod 770 /mnt/client_scratch
              EOF

  tags = {
    Name = "ec2-driftwood-data-workbench-${var.environment}"
  }
}
```

---

### `outputs.tf`

```hcl
output "instance_id" {
  description = "The ID of the EC2 Instance."
  value       = aws_instance.data_workbench.id
}

output "ssm_connect_command" {
  description = "AWS CLI command for developers to connect securely via SSM."
  value       = "aws ssm start-session --target ${aws_instance.data_workbench.id} --region ${var.aws_region}"
}

output "kms_key_arn" {
  description = "ARN of the KMS Key securing instance volumes."
  value       = aws_kms_key.ebs_encryption.arn
}
```

---

### Operational Runbook for Developers

1. **Accessing the Workstation**:
   Developers do **not** use SSH or standard public IPs. Instead, they authenticate through the AWS CLI using their SSO/IAM credentials and execute the command provided in the Terraform output:
   ```bash
   aws ssm start-session --target i-xxxxxxxxxxxxxxxxx --region ca-central-1
   ```

2. **Data Processing Location**:
   Developers must run all job outputs, temporary scratch files, and ETL transformations on the high-performance volume mounted at `/mnt/client_scratch`, which is backed by the KMS-encrypted EBS secondary drive.