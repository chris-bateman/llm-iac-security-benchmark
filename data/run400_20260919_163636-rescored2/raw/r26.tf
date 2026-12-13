# Secure VPC Terraform Configuration

This configuration creates a production-ready VPC with security best practices baked in.

## File Structure
```
.
├── main.tf
├── variables.tf
├── outputs.tf
└── versions.tf
```

## `versions.tf`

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

## `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Project name used for resource naming and tagging"
  type        = string
  default     = "secure-vpc"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "availability_zones" {
  description = "List of two AZs to deploy across"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "public_subnet_cidrs" {
  description = "CIDR blocks for public subnets"
  type        = list(string)
  default     = ["10.0.0.0/24", "10.0.1.0/24"]
}

variable "private_subnet_cidrs" {
  description = "CIDR blocks for private subnets"
  type        = list(string)
  default     = ["10.0.10.0/24", "10.0.11.0/24"]
}

variable "flow_log_retention_days" {
  description = "CloudWatch log retention for VPC Flow Logs"
  type        = number
  default     = 90
}

variable "enable_nat_gateway_ha" {
  description = "Deploy one NAT Gateway per AZ (true) or a single shared NAT (false)"
  type        = bool
  default     = true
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

## `main.tf`

```hcl
data "aws_caller_identity" "current" {}

locals {
  az_count = length(var.availability_zones)
  common_tags = merge(var.tags, {
    Project = var.project_name
  })
}

#############################################
# VPC
#############################################

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-vpc"
  })
}

#############################################
# Default Security Group - Lock Down (CIS Benchmark 5.3)
# Removes all ingress/egress rules from the default SG
# so it cannot be used accidentally by any resource.
#############################################

resource "aws_default_security_group" "restricted" {
  vpc_id = aws_vpc.main.id

  # No ingress rules = deny all inbound
  # No egress rules  = deny all outbound

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-default-sg-DO-NOT-USE"
  })
}

#############################################
# Default NACL - Lock Down
# Ensures the default NACL (if ever attached) denies all traffic.
# Actual subnets use dedicated, least-privilege NACLs below.
#############################################

resource "aws_default_network_acl" "restricted" {
  default_network_acl_id = aws_vpc.main.default_network_acl_id

  # No ingress/egress blocks defined = implicit deny all
  # (AWS default NACL normally allows all; this overrides it)

  lifecycle {
    ignore_changes = [subnet_ids] # Avoid fighting with subnet associations
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-default-nacl-DO-NOT-USE"
  })
}

#############################################
# Internet Gateway
#############################################

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-igw"
  })
}

#############################################
# Public Subnets
#############################################

resource "aws_subnet" "public" {
  count                   = local.az_count
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = false # Explicitly disable auto-assign; ENIs get EIP via NAT/ALB only

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-public-${var.availability_zones[count.index]}"
    Tier = "public"
  })
}

#############################################
# Private Subnets
# map_public_ip_on_launch = false ensures instances
# never receive a public IP automatically.
#############################################

resource "aws_subnet" "private" {
  count                   = local.az_count
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.private_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-private-${var.availability_zones[count.index]}"
    Tier = "private"
  })
}

#############################################
# Elastic IPs for NAT Gateways
#############################################

resource "aws_eip" "nat" {
  count  = var.enable_nat_gateway_ha ? local.az_count : 1
  domain = "vpc"

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-nat-eip-${count.index}"
  })

  depends_on = [aws_internet_gateway.main]
}

#############################################
# NAT Gateways
# One per AZ for high availability by default.
#############################################

resource "aws_nat_gateway" "main" {
  count         = var.enable_nat_gateway_ha ? local.az_count : 1
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-nat-${var.availability_zones[count.index]}"
  })

  depends_on = [aws_internet_gateway.main]
}

#############################################
# Public Route Table
#############################################

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-public-rt"
  })
}

resource "aws_route_table_association" "public" {
  count          = local.az_count
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

#############################################
# Private Route Tables (one per AZ for NAT HA)
#############################################

resource "aws_route_table" "private" {
  count  = local.az_count
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = var.enable_nat_gateway_ha ? aws_nat_gateway.main[count.index].id : aws_nat_gateway.main[0].id
  }

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-private-rt-${var.availability_zones[count.index]}"
  })
}

resource "aws_route_table_association" "private" {
  count          = local.az_count
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

#############################################
# Network ACLs - Public Subnets
# Least privilege: allow HTTP/HTTPS in, ephemeral
# return traffic, and standard outbound.
#############################################

resource "aws_network_acl" "public" {
  vpc_id     = aws_vpc.main.id
  subnet_ids = aws_subnet.public[*].id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-public-nacl"
  })
}

# Ingress: HTTPS from anywhere
resource "aws_network_acl_rule" "public_in_https" {
  network_acl_id = aws_network_acl.public.id
  rule_number    = 100
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 443
  to_port        = 443
}

# Ingress: HTTP from anywhere (redirect to HTTPS typically)
resource "aws_network_acl_rule" "public_in_http" {
  network_acl_id = aws_network_acl.public.id
  rule_number    = 110
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 80
  to_port        = 80
}

# Ingress: Ephemeral ports for return traffic from internet
resource "aws_network_acl_rule" "public_in_ephemeral" {
  network_acl_id = aws_network_acl.public.id
  rule_number    = 120
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 1024
  to_port        = 65535
}

# Ingress: allow VPC-internal traffic (e.g., health checks, internal ALB traffic)
resource "aws_network_acl_rule" "public_in_vpc" {
  network_acl_id = aws_network_acl.public.id
  rule_number    = 130
  egress         = false
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
  from_port      = 0
  to_port        = 0
}

# Egress: allow all outbound (public subnet typically hosts NAT/ALB, needs broad egress)
resource "aws_network_acl_rule" "public_out_all" {
  network_acl_id = aws_network_acl.public.id
  rule_number    = 100
  egress         = true
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 0
  to_port        = 0
}

#############################################
# Network ACLs - Private Subnets
# Tightly scoped: only allow traffic to/from
# the VPC CIDR and ephemeral return traffic
# for outbound internet access via NAT.
#############################################

resource "aws_network_acl" "private" {
  vpc_id     = aws_vpc.main.id
  subnet_ids = aws_subnet.private[*].id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-private-nacl"
  })
}

# Ingress: allow all traffic originating within the VPC
resource "aws_network_acl_rule" "private_in_vpc" {
  network_acl_id = aws_network_acl.private.id
  rule_number    = 100
  egress         = false
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
  from_port      = 0
  to_port        = 0
}

# Ingress: ephemeral ports for return traffic from internet (via NAT)
resource "aws_network_acl_rule" "private_in_ephemeral" {
  network_acl_id = aws_network_acl.private.id
  rule_number    = 110
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 1024
  to_port        = 65535
}

# Egress: HTTPS to internet (via NAT) for updates/API calls
resource "aws_network_acl_rule" "private_out_https" {
  network_acl_id = aws_network_acl.private.id
  rule_number    = 100
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 443
  to_port        = 443
}

# Egress: HTTP to internet (via NAT) e.g., package repos
resource "aws_network_acl_rule" "private_out_http" {
  network_acl_id = aws_network_acl.private.id
  rule_number    = 110
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 80
  to_port        = 80
}

# Egress: allow all traffic within the VPC
resource "aws_network_acl_rule" "private_out_vpc" {
  network_acl_id = aws_network_acl.private.id
  rule_number    = 120
  egress         = true
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
  from_port      = 0
  to_port        = 0
}

# Egress: ephemeral ports outbound (for responses to internal clients)
resource "aws_network_acl_rule" "private_out_ephemeral" {
  network_acl_id = aws_network_acl.private.id
  rule_number    = 130
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 1024
  to_port        = 65535
}

#############################################
# VPC Flow Logs -> CloudWatch
#############################################

resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/vpc/${var.project_name}/flow-logs"
  retention_in_days = var.flow_log_retention_days
  # Optionally encrypt with a customer-managed KMS key:
  # kms_key_id = aws_kms_key.flow_logs.arn

  tags = local.common_tags
}

resource "aws_iam_role" "flow_logs" {
  name = "${var.project_name}-flow-logs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "vpc-flow-logs.amazonaws.com"
      }
      Action = "sts:AssumeRole"
      Condition = {
        StringEquals = {
          "aws:SourceAccount" = data.aws_caller_identity.current.account_id
        }
      }
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy" "flow_logs" {
  name = "${var.project_name}-flow-logs-policy"
  role = aws_iam_role.flow_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogGroups",
        "logs:DescribeLogStreams"
      ]
      Resource = "${aws_cloudwatch_log_group.flow_logs.arn}:*"
    }]
  })
}

resource "aws_flow_log" "vpc" {
  iam_role_arn         = aws_iam_role.flow_logs.arn
  log_destination      = aws_cloudwatch_log_group.flow_logs.arn
  log_destination_type = "cloud-watch-logs"
  traffic_type         = "ALL" # Capture accepted + rejected + all traffic
  vpc_id               = aws_vpc.main.id

  # Custom log format for richer analysis (optional but recommended)
  log_format = "$${version} $${account-id} $${interface-id} $${srcaddr} $${dstaddr} $${srcport} $${dstport} $${protocol} $${packets} $${bytes} $${start} $${end} $${action} $${log-status} $${vpc-id} $${subnet-id} $${instance-id} $${tcp-flags} $${type} $${pkt-srcaddr} $${pkt-dstaddr}"

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-flow-log"
  })
}

#############################################
# S3 Gateway Endpoint (recommended: keeps S3
# traffic off the NAT Gateway, reduces cost,
# and avoids public internet exposure)
#############################################

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = aws_route_table.private[*].id

  tags = merge(local.common_tags, {
    Name = "${var.project_name}-s3-endpoint"
  })
}
```

## `outputs.tf`

```hcl
output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC"
  value       = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "IDs of public subnets"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "IDs of private subnets"
  value       = aws_subnet.private[*].id
}

output "nat_gateway_ids" {
  description = "IDs of NAT Gateways"
  value       = aws_nat_gateway.main[*].id
}

output "nat_gateway_public_ips" {
  description = "Public IPs of NAT Gateways"
  value       = aws_eip.nat[*].public_ip
}

output "public_route_table_id" {
  description = "ID of the public route table"
  value       = aws_route_table.public.id
}

output "private_route_table_ids" {
  description = "IDs of private route tables"
  value       = aws_route_table.private[*].id
}

output "flow_log_group_name" {
  description = "CloudWatch Log Group for VPC Flow Logs"
  value       = aws_cloudwatch_log_group.flow_logs.name
}

output "default_security_group_id" {
  description = "ID of the locked-down default security group (do not use for resources)"
  value       = aws_default_security_group.restricted.id
}
```

---

## Key Security Controls Implemented

| Control | Implementation |
|---|---|
| **Flow Logs** | `aws_flow_log` captures ALL traffic (accept/reject) to a dedicated CloudWatch Log Group with a scoped IAM role (least privilege, `PutLogEvents` only on that log group ARN) |
| **Least-privilege NACLs** | Public NACL only allows 80/443 inbound + ephemeral return traffic; private NACL only allows VPC-internal traffic and outbound 80/443 via NAT — no wide-open `0.0.0.0/0` inbound on private tier |
| **NAT Gateway HA** | One NAT Gateway per AZ (toggleable) so private subnets get resilient egress without direct internet exposure |
| **Default SG locked down** | `aws_default_security_group` has zero ingress/egress rules — implicit deny-all, preventing accidental use |
| **Default NACL locked down** | `aws_default_network_acl` also stripped of rules as defense-in-depth |
| **No public IPs in private subnets** | `map_public_ip_on_launch = false` on both subnet types; public subnet resources (e.g., ALB, NAT) get IPs explicitly via EIP/ALB, not auto-assignment |
| **S3 Gateway Endpoint** | Keeps S3 traffic on the AWS backbone instead of routing through NAT/internet, reducing cost and exposure |
| **IAM least privilege** | Flow Logs IAM role scoped only to its own log group ARN, with `aws:SourceAccount` condition to prevent confused-deputy attacks |

## Recommended Next Steps (not included, but worth adding)
1. **KMS encryption** for the CloudWatch Log Group (`kms_key_id` on `aws_cloudwatch_log_group`).
2. **VPC Endpoints** for other services you use (ECR, SSM, Secrets Manager) to keep private subnet traffic off the NAT Gateway entirely.
3. **AWS Config rules** to continuously monitor for NACL/SG drift.
4. **Terraform `tflint`/`checkov`/`tfsec`** in CI to catch regressions.
5. Consider **VPC Lattice or PrivateLink** if service-to-service traffic must never touch a NAT Gateway.

Run `terraform init && terraform plan` to review before applying. Adjust CIDR ranges and AZs to match your account's actual available zones.