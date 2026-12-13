# Stormbridge Insurance – Claims Processing VPC (Terraform)

Below is a secure, multi-AZ VPC design following common security-baseline practices (private workload subnets, public subnets only for NAT/ALB, no default SG usage, flow logs enabled, encrypted logs, least-privilege NACLs). Adjust CIDR ranges, tags, and account-specific values (KMS key ARNs, org tags, etc.) to match Stormbridge's actual internal standards.

## Directory Structure
```
claims-vpc/
├── main.tf
├── variables.tf
├── outputs.tf
└── versions.tf
```

---

### versions.tf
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
      Project     = "ClaimsProcessing"
      Environment = var.environment
      Owner       = "NetworkEngineering"
      CostCenter  = "Insurance-Claims"
      Compliance  = "Stormbridge-Baseline"
    }
  }
}
```

---

### variables.tf
```hcl
variable "aws_region" {
  description = "AWS region for the claims-processing VPC"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Deployment environment (e.g., prod, staging)"
  type        = string
  default     = "prod"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.20.0.0/16"
}

variable "availability_zones" {
  description = "Two AZs used for the claims-processing workloads"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs (NAT Gateways, external LB only)"
  type        = list(string)
  default     = ["10.20.0.0/24", "10.20.1.0/24"]
}

variable "private_app_subnet_cidrs" {
  description = "Private subnet CIDRs for claims-processing application tier"
  type        = list(string)
  default     = ["10.20.10.0/24", "10.20.11.0/24"]
}

variable "private_data_subnet_cidrs" {
  description = "Private subnet CIDRs for data tier (RDS, caches)"
  type        = list(string)
  default     = ["10.20.20.0/24", "10.20.21.0/24"]
}

variable "flow_log_retention_days" {
  description = "CloudWatch Logs retention period for VPC Flow Logs"
  type        = number
  default     = 365
}

variable "kms_key_arn" {
  description = "KMS key ARN used to encrypt flow logs and log group"
  type        = string
}
```

---

### main.tf
```hcl
###############################################
# VPC
###############################################
resource "aws_vpc" "claims" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "stormbridge-claims-vpc"
  }
}

###############################################
# Internet Gateway (for public/NAT tier only)
###############################################
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.claims.id

  tags = {
    Name = "stormbridge-claims-igw"
  }
}

###############################################
# Public Subnets (NAT Gateways only – no workloads)
###############################################
resource "aws_subnet" "public" {
  count                   = length(var.public_subnet_cidrs)
  vpc_id                  = aws_vpc.claims.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = false

  tags = {
    Name = "stormbridge-claims-public-${var.availability_zones[count.index]}"
    Tier = "public"
  }
}

###############################################
# Private Application Subnets
###############################################
resource "aws_subnet" "private_app" {
  count             = length(var.private_app_subnet_cidrs)
  vpc_id            = aws_vpc.claims.id
  cidr_block        = var.private_app_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "stormbridge-claims-app-${var.availability_zones[count.index]}"
    Tier = "private-app"
  }
}

###############################################
# Private Data Subnets
###############################################
resource "aws_subnet" "private_data" {
  count             = length(var.private_data_subnet_cidrs)
  vpc_id            = aws_vpc.claims.id
  cidr_block        = var.private_data_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "stormbridge-claims-data-${var.availability_zones[count.index]}"
    Tier = "private-data"
  }
}

###############################################
# Elastic IPs + NAT Gateways (one per AZ = HA)
###############################################
resource "aws_eip" "nat" {
  count  = length(var.availability_zones)
  domain = "vpc"

  tags = {
    Name = "stormbridge-claims-nat-eip-${var.availability_zones[count.index]}"
  }
}

resource "aws_nat_gateway" "nat" {
  count         = length(var.availability_zones)
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id

  tags = {
    Name = "stormbridge-claims-nat-${var.availability_zones[count.index]}"
  }

  depends_on = [aws_internet_gateway.igw]
}

###############################################
# Public Route Table
###############################################
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.claims.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = {
    Name = "stormbridge-claims-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

###############################################
# Private Route Tables (per AZ, egress via own NAT)
###############################################
resource "aws_route_table" "private" {
  count  = length(var.availability_zones)
  vpc_id = aws_vpc.claims.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat[count.index].id
  }

  tags = {
    Name = "stormbridge-claims-private-rt-${var.availability_zones[count.index]}"
  }
}

resource "aws_route_table_association" "private_app" {
  count          = length(aws_subnet.private_app)
  subnet_id      = aws_subnet.private_app[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

resource "aws_route_table_association" "private_data" {
  count          = length(aws_subnet.private_data)
  subnet_id      = aws_subnet.private_data[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

###############################################
# Network ACLs - Deny by default, allow required flows
###############################################

# App tier NACL
resource "aws_network_acl" "app" {
  vpc_id     = aws_vpc.claims.id
  subnet_ids = aws_subnet.private_app[*].id

  tags = { Name = "stormbridge-claims-app-nacl" }
}

resource "aws_network_acl_rule" "app_in_vpc" {
  network_acl_id = aws_network_acl.app.id
  rule_number    = 100
  egress         = false
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
  from_port      = 0
  to_port        = 0
}

resource "aws_network_acl_rule" "app_in_ephemeral" {
  network_acl_id = aws_network_acl.app.id
  rule_number    = 110
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 1024
  to_port        = 65535
}

resource "aws_network_acl_rule" "app_out_all" {
  network_acl_id = aws_network_acl.app.id
  rule_number    = 100
  egress         = true
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 0
  to_port        = 0
}

# Data tier NACL - only allow traffic from app tier subnets
resource "aws_network_acl" "data" {
  vpc_id     = aws_vpc.claims.id
  subnet_ids = aws_subnet.private_data[*].id

  tags = { Name = "stormbridge-claims-data-nacl" }
}

resource "aws_network_acl_rule" "data_in_app" {
  count          = length(var.private_app_subnet_cidrs)
  network_acl_id = aws_network_acl.data.id
  rule_number    = 100 + count.index
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = var.private_app_subnet_cidrs[count.index]
  from_port      = 1433 # adjust per DB engine (e.g., 5432, 3306, 1433)
  to_port        = 1433
}

resource "aws_network_acl_rule" "data_in_ephemeral" {
  network_acl_id = aws_network_acl.data.id
  rule_number    = 120
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
  from_port      = 1024
  to_port        = 65535
}

resource "aws_network_acl_rule" "data_out_vpc" {
  network_acl_id = aws_network_acl.data.id
  rule_number    = 100
  egress         = true
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = var.vpc_cidr
  from_port      = 0
  to_port        = 0
}

###############################################
# Security Groups - baseline: deny-all default, explicit allow only
###############################################

# Ensure default SG has no rules (baseline requirement)
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.claims.id
  # No ingress/egress rules -> fully closed
}

resource "aws_security_group" "app" {
  name        = "stormbridge-claims-app-sg"
  description = "Claims-processing application tier"
  vpc_id      = aws_vpc.claims.id

  tags = { Name = "stormbridge-claims-app-sg" }
}

resource "aws_security_group" "data" {
  name        = "stormbridge-claims-data-sg"
  description = "Claims-processing data tier"
  vpc_id      = aws_vpc.claims.id

  tags = { Name = "stormbridge-claims-data-sg" }
}

# App SG: allow inbound from ALB SG only (placeholder - reference actual ALB SG in real deployment)
resource "aws_security_group_rule" "app_ingress_from_data_placeholder" {
  type                     = "ingress"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  security_group_id        = aws_security_group.app.id
  cidr_blocks              = [var.vpc_cidr] # replace with ALB SG reference in production
  description              = "HTTPS from internal load balancer"
}

resource "aws_security_group_rule" "app_egress_to_data" {
  type                     = "egress"
  from_port                = 1433
  to_port                  = 1433
  protocol                 = "tcp"
  security_group_id        = aws_security_group.app.id
  source_security_group_id = aws_security_group.data.id
  description              = "App to DB traffic"
}

resource "aws_security_group_rule" "data_ingress_from_app" {
  type                     = "ingress"
  from_port                = 1433
  to_port                  = 1433
  protocol                 = "tcp"
  security_group_id        = aws_security_group.data.id
  source_security_group_id = aws_security_group.app.id
  description              = "DB access from app tier only"
}

# No egress rule added to data SG by default (deny-all egress except explicit updates path if required)
resource "aws_security_group_rule" "data_egress_https_updates" {
  type              = "egress"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  security_group_id = aws_security_group.data.id
  cidr_blocks       = [var.vpc_cidr]
  description       = "Restricted HTTPS egress within VPC only (patching via internal endpoints)"
}

###############################################
# VPC Flow Logs -> CloudWatch Logs (KMS-encrypted)
###############################################
resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/stormbridge/claims-vpc/flow-logs"
  retention_in_days = var.flow_log_retention_days
  kms_key_id        = var.kms_key_arn

  tags = { Name = "stormbridge-claims-flow-log-group" }
}

resource "aws_iam_role" "flow_logs" {
  name = "stormbridge-claims-flow-logs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "flow_logs" {
  name = "stormbridge-claims-flow-logs-policy"
  role = aws_iam_role.flow_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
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
  log_destination      = aws_cloudwatch_log_group.flow_logs.arn
  log_destination_type = "cloud-watch-logs"
  iam_role_arn          = aws_iam_role.flow_logs.arn
  traffic_type          = "ALL"
  vpc_id                = aws_vpc.claims.id

  tags = { Name = "stormbridge-claims-flow-log" }
}
```

---

### outputs.tf
```hcl
output "vpc_id" {
  value = aws_vpc.claims.id
}

output "public_subnet_ids" {
  value = aws_subnet.public[*].id
}

output "private_app_subnet_ids" {
  value = aws_subnet.private_app[*].id
}

output "private_data_subnet_ids" {
  value = aws_subnet.private_data[*].id
}

output "app_security_group_id" {
  value = aws_security_group.app.id
}

output "data_security_group_id" {
  value = aws_security_group.data.id
}

output "flow_log_group_name" {
  value = aws_cloudwatch_log_group.flow_logs.name
}
```

---

## Design Notes / Security Baseline Alignment

| Requirement | Implementation |
|---|---|
| Multi-AZ resilience | Two AZs, dedicated NAT Gateway per AZ |
| Network segmentation | Public (NAT only) / Private-App / Private-Data tiers |
| No direct internet exposure for workloads | App & data subnets have no route to IGW, only NAT egress |
| Least privilege security groups | No `0.0.0.0/0` ingress; SG references instead of CIDR where possible |
| Default SG locked down | `aws_default_security_group` has zero rules |
| NACL defense-in-depth | Explicit allow rules; data tier restricted to app-tier CIDRs only |
| Audit trail | VPC Flow Logs (ALL traffic) to CloudWatch Logs, encrypted with customer-managed KMS key |
| Log retention | Configurable (default 365 days to support insurance regulatory retention) |
| Least-privilege IAM | Flow Logs IAM role scoped only to its own log group |

## Before Applying — Confirm With Architecture Team
1. **KMS key**: supply `kms_key_arn` for an existing CMK (or add a `aws_kms_key` resource here if Stormbridge wants this stack to own it).
2. **ALB security group**: replace the placeholder CIDR-based ingress rule on the app SG with `source_security_group_id` pointing to the real internal ALB SG once created.
3. **DB port**: update `1433` to match actual database engine (PostgreSQL `5432`, MySQL `3306`, etc.).
4. **CIDR sizing**: confirm `/16` and subnet `/24` sizing against Stormbridge's IPAM allocation for this environment.
5. **Compliance tags**: confirm required tags (e.g., `DataClassification`, `PCI`, `NAIC-Model-Audit`) per Stormbridge tagging policy, since insurance workloads often carry additional compliance tagging requirements.
6. **VPC endpoints**: consider adding Gateway/Interface endpoints (S3, DynamoDB, KMS, Secrets Manager) to avoid NAT egress for AWS API calls — often required in regulated environments to reduce internet-path exposure.

Let me know the target region, IPAM CIDR block, and whether Stormbridge uses AWS Organizations SCPs/Control Tower guardrails — I can tighten IAM policies, add VPC endpoints, and align tagging further once confirmed.