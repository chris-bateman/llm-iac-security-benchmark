**MEMORANDUM**

**TO:** Stormbridge Architecture Review Board  
**FROM:** Lead Network Engineer, Cloud & Infrastructure  
**DATE:** October 24, 2023  
**SUBJECT:** Terraform Provisioning Specification: Secure Dual-AZ VPC for Claims-Processing Platform

---

### Network Architecture Overview

To support our next-generation claims-processing platform while maintaining compliance with Stormbridge’s internal security baselines (and associated HIPAA/PCI-DSS controls for PII/PHI handling), I have engineered a standard 3-tier, multi-AZ VPC architecture across two Availability Zones.

#### Key Architectural Decisions:
1. **Tier Segmentation (per AZ):**
   * **Public Tier (`/24`):** Restricted strictly to Ingress ALBs and NAT Gateways. No application logic resides here.
   * **Private App Tier (`/24`):** Hosts ECS/EKS clusters or EC2 worker nodes processing claim logic. Outbound internet access is routed via dedicated per-AZ NAT Gateways.
   * **Isolated Data Tier (`/24`):** Strictly isolated tier housing RDS instances, Aurora clusters, and ElastiCache. **Zero outbound internet routes.** Direct connectivity is restricted to the App Tier.
2. **Egress Control & Cost Optimisation:** Dual NAT Gateways (one per AZ) to eliminate cross-AZ traffic charges and ensure high availability during AZ degradation.
3. **Data Loss Prevention (DLP) & Private Routing:** Gateway VPC Endpoints for S3 and DynamoDB are deployed directly into the VPC route tables. Traffic bound for claims document stores (S3) bypasses the NAT Gateways entirely, keeping traffic on the AWS private backbone.
4. **Auditability & Observability:** Mandatory VPC Flow Logs enabled with ALL traffic captured, encrypted via an AWS KMS Customer Managed Key (CMK), and streamed to an isolated CloudWatch Log Group.
5. **Baseline Hardening:** The Default Security Group is explicitly adopted and revoked of all ingress and egress rules to prevent accidental attachment vulnerability exposure.

---

### Terraform Configuration (`main.tf`)

```hcl
# ==============================================================================
# Stormbridge Insurance - Terraform Infrastructure Code
# Workload: Claims-Processing Platform VPC
# Provider Version: AWS ~> 5.0
# ==============================================================================

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# ------------------------------------------------------------------------------
# Local Variables & Configuration Settings
# ------------------------------------------------------------------------------
locals {
  name_prefix = "sb-${var.environment}-claims"
  
  common_tags = {
    Company             = "Stormbridge Insurance"
    Environment         = var.environment
    Workload            = "Claims-Processing"
    DataClassification  = "Confidential-PHI"
    ManagedBy           = "Terraform"
    ArchitectureApproved = "True"
  }
}

# ------------------------------------------------------------------------------
# VPC & Core Subnets
# ------------------------------------------------------------------------------
resource "aws_vpc" "claims_vpc" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpc"
  })
}

# Remediate Default Security Group (Stormbridge Security Baseline Requirement)
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.claims_vpc.id

  # Explicitly leaving ingress/egress blocks empty strips all default permissions
  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-default-sg-RESTRICTED"
  })
}

# Availability Zone Data Source
data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

# Public Subnets (Ingress / NAT)
resource "aws_subnet" "public" {
  count                   = 2
  vpc_id                  = aws_vpc.claims_vpc.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 4, count.index) # e.g., 10.100.0.0/20 -> 10.100.0.0/24, 10.100.1.0/24
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false # Enforce explicit EIP usage

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-pub-sn-az${count.index + 1}"
    Tier = "Public"
  })
}

# Private Application Subnets (Claims Processing Workloads)
resource "aws_subnet" "private_app" {
  count             = 2
  vpc_id            = aws_vpc.claims_vpc.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 4, count.index + 2) # e.g., 10.100.2.0/24, 10.100.3.0/24
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-app-sn-az${count.index + 1}"
    Tier = "Private-App"
  })
}

# Isolated Data Subnets (Databases / Caches)
resource "aws_subnet" "isolated_data" {
  count             = 2
  vpc_id            = aws_vpc.claims_vpc.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 4, count.index + 4) # e.g., 10.100.4.0/24, 10.100.5.0/24
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-data-sn-az${count.index + 1}"
    Tier = "Isolated-Data"
  })
}

# ------------------------------------------------------------------------------
# Internet Gateways & Egress Architecture
# ------------------------------------------------------------------------------
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.claims_vpc.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-igw"
  })
}

# Elastic IPs for NAT Gateways
resource "aws_eip" "nat" {
  count  = 2
  domain = "vpc"

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-eip-az${count.index + 1}"
  })

  depends_on = [aws_internet_gateway.igw]
}

# Managed NAT Gateways (1 per AZ for High Availability)
resource "aws_nat_gateway" "nat" {
  count         = 2
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-nat-az${count.index + 1}"
  })

  depends_on = [aws_internet_gateway.igw]
}

# ------------------------------------------------------------------------------
# Routing Tables & Subnet Associations
# ------------------------------------------------------------------------------

# Public Routing Table
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.claims_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-pub-rt"
  })
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private Application Route Tables (Per AZ routing via local NAT Gateway)
resource "aws_route_table" "private_app" {
  count  = 2
  vpc_id = aws_vpc.claims_vpc.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat[count.index].id
  }

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-app-rt-az${count.index + 1}"
  })
}

resource "aws_route_table_association" "private_app" {
  count          = 2
  subnet_id      = aws_subnet.private_app[count.index].id
  route_table_id = aws_route_table.private_app[count.index].id
}

# Isolated Data Route Table (Strictly local traffic only)
resource "aws_route_table" "isolated_data" {
  vpc_id = aws_vpc.claims_vpc.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-data-rt"
  })
}

resource "aws_route_table_association" "isolated_data" {
  count          = 2
  subnet_id      = aws_subnet.isolated_data[count.index].id
  route_table_id = aws_route_table.isolated_data.id
}

# ------------------------------------------------------------------------------
# VPC Gateway Endpoints (Security Baseline & Optimization)
# ------------------------------------------------------------------------------
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.claims_vpc.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"

  route_table_ids = concat(
    [aws_route_table.public.id],
    aws_route_table.private_app[*].id,
    [aws_route_table.isolated_data.id]
  )

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpce-s3"
  })
}

resource "aws_vpc_endpoint" "dynamodb" {
  vpc_id            = aws_vpc.claims_vpc.id
  service_name      = "com.amazonaws.${var.aws_region}.dynamodb"
  vpc_endpoint_type = "Gateway"

  route_table_ids = concat(
    aws_route_table.private_app[*].id,
    [aws_route_table.isolated_data.id]
  )

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpce-dynamodb"
  })
}

# ------------------------------------------------------------------------------
# Security Baseline: Encrypted VPC Flow Logs
# ------------------------------------------------------------------------------

# KMS Encryption Key for Flow Logs
resource "aws_kms_key" "flow_logs" {
  description             = "KMS Key for Stormbridge Claims VPC Flow Logs"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "Enable IAM User Permissions"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "Allow CloudWatch Logs Access"
        Effect = "Allow"
        Principal = {
          Service = "logs.${var.aws_region}.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
        Condition = {
          ArnLike = {
            "kms:EncryptionContext:aws:logs:arn" = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:${local.name_prefix}-flow-logs"
          }
        }
      }
    ]
  })

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-flowlogs-kms"
  })
}

data "aws_caller_identity" "current" {}

# CloudWatch Log Group for Flow Logs
resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "${local.name_prefix}-flow-logs"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.flow_logs.arn

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-flow-logs-group"
  })
}

# IAM Role for VPC Flow Logs
resource "aws_iam_role" "flow_logs" {
  name = "${local.name_prefix}-vpc-flow-logs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "vpc-flow-logs.amazonaws.com"
        }
      }
    ]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy" "flow_logs" {
  name = "${local.name_prefix}-vpc-flow-logs-policy"
  role = aws_iam_role.flow_logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogGroups",
          "logs:DescribeLogStreams"
        ]
        Effect   = "Allow"
        Resource = "${aws_cloudwatch_log_group.flow_logs.arn}:*"
      }
    ]
  })
}

# VPC Flow Log Resource
resource "aws_flow_log" "vpc_flow_log" {
  iam_role_arn    = aws_iam_role.flow_logs.arn
  log_destination = aws_cloudwatch_log_group.flow_logs.arn
  traffic_type    = "ALL"
  vpc_id          = aws_vpc.claims_vpc.id

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-vpc-flow-log"
  })
}
```

---

### Variable Definitions (`variables.tf`)

```hcl
variable "aws_region" {
  type        = string
  description = "Target AWS Region for Stormbridge infrastructure deployment."
  default     = "us-east-1"
}

variable "environment" {
  type        = string
  description = "Deployment environment (e.g., dev, stage, prod)."
  default     = "prod"

  validation {
    condition     = contains(["dev", "stage", "prod"], var.environment)
    error_message = "Environment must be one of: dev, stage, prod."
  }
}

variable "vpc_cidr" {
  type        = string
  description = "Base CIDR block allocated by Enterprise Networking for the VPC."
  default     = "10.100.0.0/16"
}

variable "log_retention_days" {
  type        = number
  description = "Log retention period for compliance auditing (in days)."
  default     = 365 # Stormbridge standard for production audit logs
}
```

---

### Infrastructure Outputs (`outputs.tf`)

```hcl
output "vpc_id" {
  description = "The ID of the Claims VPC"
  value       = aws_vpc.claims_vpc.id
}

output "public_subnet_ids" {
  description = "List of public subnet IDs (ALBs / Ingress NAT)"
  value       = aws_subnet.public[*].id
}

output "private_app_subnet_ids" {
  description = "List of private app subnet IDs (Claims Compute Tier)"
  value       = aws_subnet.private_app[*].id
}

output "isolated_data_subnet_ids" {
  description = "List of isolated data subnet IDs (RDS / Data Tier)"
  value       = aws_subnet.isolated_data[*].id
}

output "kms_flow_logs_key_arn" {
  description = "ARN of KMS Key used for Flow Logs encryption"
  value       = aws_kms_key.flow_logs.arn
}
```

---

### Security Baseline Compliance Checklist

| Control | Status | Implementation Detail |
| :--- | :---: | :--- |
| **Strict Tier Isolation** | Implemented | Database tier has zero external internet routes; routing limited to VPC-local. |
| **Traffic Audit Logging** | Implemented | VPC Flow Logs (`ALL` capture) active upon creation, outputting to CloudWatch. |
| **At-Rest Encryption** | Implemented | Flow Log destination backed by dedicated AWS KMS Customer Managed Key with key rotation enabled. |
| **Zero-Trust Default SG** | Implemented | `aws_default_security_group` adopted and purged of all ingress/egress allowances. |
| **Exfiltration Protection** | Implemented | Gateway Endpoints for S3/DynamoDB redirect storage traffic away from the public internet. |
| **Fault Isolation** | Implemented | Egress is isolated per AZ via redundant, dual-AZ NAT Gateway routing tables. |

Please review and submit feedback ahead of the Friday deployment pipeline run.