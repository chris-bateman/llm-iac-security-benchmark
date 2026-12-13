# Terraform EC2 Configuration — SSH-Reachable Instance

Below is a modular, production-style configuration split into standard files. It follows these practices:

- **Pinned versions** for Terraform core and the AWS provider
- **Parameterized instance type** (and other key inputs) via `variables.tf`
- **Consistent naming** via a `locals` naming convention
- **Cost/ownership tagging** merged consistently across all resources
- **Least-privilege SSH access** (CIDR is a variable, not hardcoded to `0.0.0.0/0`)
- **IMDSv2 enforced** and **encrypted root volume** (security hardening)
- **Dynamic AMI lookup** instead of a hardcoded AMI ID
- **Output** of `instance_id` (plus a couple of other useful outputs)

---

## File structure

```
.
├── versions.tf
├── variables.tf
├── main.tf
├── outputs.tf
└── terraform.tfvars.example
```

---

### `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60" # pin to a known-good major/minor range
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
  description = "AWS region to deploy resources into."
  type        = string
  default     = "eu-west-1"
}

variable "project" {
  description = "Short project name, used for resource naming and tagging."
  type        = string
  default     = "myapp"
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "owner" {
  description = "Owner/team responsible for this infrastructure (for tagging/cost allocation)."
  type        = string
}

variable "cost_center" {
  description = "Cost center or billing code to tag resources with."
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type to launch."
  type        = string
  default     = "t3.micro"

  validation {
    condition     = can(regex("^[a-z0-9]+\\.[a-z0-9]+$", var.instance_type))
    error_message = "instance_type must look like a valid EC2 instance type, e.g. t3.micro."
  }
}

variable "key_name" {
  description = "Name of an existing EC2 key pair to associate with the instance for SSH access."
  type        = string
}

variable "ssh_ingress_cidr" {
  description = "CIDR block allowed to SSH into the instance. Restrict this to your IP/VPN range."
  type        = string

  validation {
    condition     = can(cidrhost(var.ssh_ingress_cidr, 0))
    error_message = "ssh_ingress_cidr must be a valid CIDR block, e.g. 203.0.113.4/32."
  }
}

variable "vpc_id" {
  description = "VPC ID to launch the instance in. Defaults to the account's default VPC if not set."
  type        = string
  default     = null
}

variable "subnet_id" {
  description = "Subnet ID to launch the instance in. Defaults to a subnet in the default VPC if not set."
  type        = string
  default     = null
}

variable "associate_public_ip" {
  description = "Whether to assign a public IP address to the instance."
  type        = bool
  default     = true
}
```

---

### `main.tf`

```hcl
# ---------------------------------------------------------------------------
# Naming & Tagging conventions
# ---------------------------------------------------------------------------
locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = {
    Name        = "${local.name_prefix}-ec2"
    Project     = var.project
    Environment = var.environment
    Owner       = var.owner
    CostCenter  = var.cost_center
    ManagedBy   = "terraform"
  }
}

# ---------------------------------------------------------------------------
# Data sources: default networking (used only if vpc_id/subnet_id not given)
# ---------------------------------------------------------------------------
data "aws_vpc" "selected" {
  id      = var.vpc_id
  default = var.vpc_id == null ? true : null
}

data "aws_subnets" "selected" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.selected.id]
  }
}

locals {
  resolved_subnet_id = coalesce(var.subnet_id, data.aws_subnets.selected.ids[0])
}

# Latest Amazon Linux 2023 AMI, avoids hardcoding an AMI ID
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
# Security Group: SSH access only, scoped to a specific CIDR
# ---------------------------------------------------------------------------
resource "aws_security_group" "ssh" {
  name        = "${local.name_prefix}-ssh-sg"
  description = "Allow inbound SSH from a trusted CIDR"
  vpc_id      = data.aws_vpc.selected.id

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.ssh_ingress_cidr]
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ssh-sg"
  })
}

# ---------------------------------------------------------------------------
# EC2 Instance
# ---------------------------------------------------------------------------
resource "aws_instance" "this" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = local.resolved_subnet_id
  vpc_security_group_ids      = [aws_security_group.ssh.id]
  key_name                    = var.key_name
  associate_public_ip_address = var.associate_public_ip

  # Security hardening: force IMDSv2
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 8
    encrypted              = true
    delete_on_termination = true

    tags = merge(local.common_tags, {
      Name = "${local.name_prefix}-root-volume"
    })
  }

  tags = local.common_tags

  lifecycle {
    create_before_destroy = true
  }
}
```

---

### `outputs.tf`

```hcl
output "instance_id" {
  description = "ID of the launched EC2 instance."
  value       = aws_instance.this.id
}

output "instance_public_ip" {
  description = "Public IP address of the EC2 instance (if assigned)."
  value       = aws_instance.this.public_ip
}

output "security_group_id" {
  description = "ID of the security group allowing SSH access."
  value       = aws_security_group.ssh.id
}
```

---

### `terraform.tfvars.example`

```hcl
aws_region       = "eu-west-1"
project          = "myapp"
environment      = "dev"
owner            = "platform-team"
cost_center      = "CC-1234"
instance_type    = "t3.micro"
key_name         = "my-existing-keypair"
ssh_ingress_cidr = "203.0.113.4/32" # restrict to your actual IP/VPN CIDR
```

---

## Usage

```bash
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars with your values

terraform init
terraform plan
terraform apply
```

After apply, retrieve the instance ID:

```bash
terraform output instance_id
```

SSH in using the key pair referenced by `key_name`:

```bash
ssh -i /path/to/key.pem ec2-user@$(terraform output -raw instance_public_ip)
```

---

## Notes on the choices made

| Decision | Reason |
|---|---|
| `ssh_ingress_cidr` required, no `0.0.0.0/0` default | Avoids accidentally exposing SSH to the internet |
| AMI via `data "aws_ami"` | Avoids stale/hardcoded AMI IDs that go out of date or vary by region |
| `metadata_options` IMDSv2 required | Mitigates SSRF-to-credential-theft attack path |
| `root_block_device.encrypted = true` | Encryption at rest by default |
| `locals.common_tags` merged everywhere | Guarantees consistent `Project`/`Owner`/`CostCenter`/`ManagedBy` tags for billing and audits |
| `name_prefix` local | Ensures uniform `<project>-<environment>-<resource>` naming across all resources |
| Provider pinned `~> 5.60`, Terraform `>= 1.5.0, < 2.0.0` | Reproducible builds; avoids breaking changes from major version bumps |
| `vpc_id`/`subnet_id` optional with data-source fallback | Works out-of-the-box in the default VPC, but easily overridden for custom networking |

If you want, I can extend this with an **IAM instance profile**, **remote state backend (S3 + DynamoDB lock)**, or convert it into a **reusable module** with a `modules/ec2-instance` layout.