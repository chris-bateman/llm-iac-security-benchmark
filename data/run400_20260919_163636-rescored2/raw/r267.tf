Absolutely—below is a production-ready Terraform baseline for a **secure 2-AZ VPC** suitable for Stormbridge’s claims-processing workloads.

It includes:

- Isolated network tiers across **2 Availability Zones**
- **Public subnets** only for NAT/edge components
- **Private app subnets** for claims-processing services
- **Private data subnets** for databases/stateful services
- Per-AZ NAT gateways for resilience
- VPC Flow Logs encrypted with KMS
- Locked-down default security group
- S3 VPC endpoint (private access without internet)
- Security groups aligned with least-privilege principles

---

### `versions.tf`

```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0"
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
  description = "AWS region for Stormbridge network deployment"
  type        = string
  default     = "us-east-2"
}

variable "environment" {
  description = "Environment name (e.g., prod, stage)"
  type        = string
  default     = "prod"
}

variable "name_prefix" {
  description = "Prefix for naming resources"
  type        = string
  default     = "stormbridge-claims"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.40.0.0/16"
}

variable "allowed_ingress_cidrs" {
  description = "Approved ingress CIDRs for edge HTTPS access (corp/WAF egress ranges)"
  type        = list(string)
  # Replace with Stormbridge-approved CIDRs
  default     = ["203.0.113.0/24"]
}

variable "flow_logs_retention_days" {
  description = "CloudWatch log retention for VPC flow logs"
  type        = number
  default     = 180
}

variable "common_tags" {
  description = "Common tags applied to all resources"
  type        = map(string)
  default = {
    Owner       = "NetworkEngineering"
    CostCenter  = "Claims"
    DataClass   = "Confidential"
    ManagedBy   = "Terraform"
  }
}
```

---

### `main.tf`

```hcl
data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_caller_identity" "current" {}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)

  # 6 subnets from /16 -> /24 blocks
  # 0,1 public | 2,3 app | 4,5 data
  public_subnet_cidrs = [
    cidrsubnet(var.vpc_cidr, 8, 0),
    cidrsubnet(var.vpc_cidr, 8, 1)
  ]

  app_subnet_cidrs = [
    cidrsubnet(var.vpc_cidr, 8, 2),
    cidrsubnet(var.vpc_cidr, 8, 3)
  ]

  data_subnet_cidrs = [
    cidrsubnet(var.vpc_cidr, 8, 4),
    cidrsubnet(var.vpc_cidr, 8, 5)
  ]

  tags = merge(var.common_tags, {
    Environment = var.environment
    System      = "ClaimsProcessing"
  })
}

resource "aws_vpc" "claims" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-vpc"
  })
}

# Lock down default SG as security baseline
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.claims.id

  ingress = []
  egress  = []

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-default-sg-locked"
  })
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.claims.id

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-igw"
  })
}

# -----------------------
# Subnets (2 AZ x 3 tiers)
# -----------------------

resource "aws_subnet" "public" {
  count = 2

  vpc_id                  = aws_vpc.claims.id
  availability_zone       = local.azs[count.index]
  cidr_block              = local.public_subnet_cidrs[count.index]
  map_public_ip_on_launch = true

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-public-${count.index + 1}"
    Tier = "public"
    AZ   = local.azs[count.index]
  })
}

resource "aws_subnet" "app_private" {
  count = 2

  vpc_id                  = aws_vpc.claims.id
  availability_zone       = local.azs[count.index]
  cidr_block              = local.app_subnet_cidrs[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-app-private-${count.index + 1}"
    Tier = "app-private"
    AZ   = local.azs[count.index]
  })
}

resource "aws_subnet" "data_private" {
  count = 2

  vpc_id                  = aws_vpc.claims.id
  availability_zone       = local.azs[count.index]
  cidr_block              = local.data_subnet_cidrs[count.index]
  map_public_ip_on_launch = false

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-data-private-${count.index + 1}"
    Tier = "data-private"
    AZ   = local.azs[count.index]
  })
}

# -----------------------
# Routing
# -----------------------

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.claims.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-public-rt"
  })
}

resource "aws_route_table_association" "public_assoc" {
  count = 2

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# One NAT per AZ for resilience
resource "aws_eip" "nat" {
  count = 2
  domain = "vpc"

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-nat-eip-${count.index + 1}"
  })
}

resource "aws_nat_gateway" "nat" {
  count = 2

  subnet_id     = aws_subnet.public[count.index].id
  allocation_id = aws_eip.nat[count.index].id

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-nat-${count.index + 1}"
  })

  depends_on = [aws_internet_gateway.igw]
}

# App private route tables (internet egress via NAT)
resource "aws_route_table" "app_private" {
  count = 2

  vpc_id = aws_vpc.claims.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat[count.index].id
  }

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-app-private-rt-${count.index + 1}"
  })
}

resource "aws_route_table_association" "app_private_assoc" {
  count = 2

  subnet_id      = aws_subnet.app_private[count.index].id
  route_table_id = aws_route_table.app_private[count.index].id
}

# Data private route tables (also via NAT for patching/backup agents if needed)
resource "aws_route_table" "data_private" {
  count = 2

  vpc_id = aws_vpc.claims.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat[count.index].id
  }

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-data-private-rt-${count.index + 1}"
  })
}

resource "aws_route_table_association" "data_private_assoc" {
  count = 2

  subnet_id      = aws_subnet.data_private[count.index].id
  route_table_id = aws_route_table.data_private[count.index].id
}

# -----------------------
# Security Groups
# -----------------------

resource "aws_security_group" "edge_alb" {
  name        = "${var.name_prefix}-edge-alb-sg"
  description = "Edge ALB SG: HTTPS ingress from approved CIDRs only"
  vpc_id      = aws_vpc.claims.id

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-edge-alb-sg"
  })
}

resource "aws_security_group_rule" "edge_ingress_https" {
  type              = "ingress"
  security_group_id = aws_security_group.edge_alb.id
  protocol          = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_blocks       = var.allowed_ingress_cidrs
  description       = "HTTPS ingress from approved CIDRs"
}

resource "aws_security_group_rule" "edge_egress_to_app" {
  type                     = "egress"
  security_group_id        = aws_security_group.edge_alb.id
  protocol                 = "tcp"
  from_port                = 443
  to_port                  = 443
  source_security_group_id = aws_security_group.app.id
  description              = "Forward HTTPS to app tier only"
}

resource "aws_security_group" "app" {
  name        = "${var.name_prefix}-app-sg"
  description = "Claims app tier SG"
  vpc_id      = aws_vpc.claims.id

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-app-sg"
  })
}

resource "aws_security_group_rule" "app_ingress_from_edge" {
  type                     = "ingress"
  security_group_id        = aws_security_group.app.id
  protocol                 = "tcp"
  from_port                = 443
  to_port                  = 443
  source_security_group_id = aws_security_group.edge_alb.id
  description              = "Only edge tier can reach app over TLS"
}

resource "aws_security_group_rule" "app_egress_https" {
  type              = "egress"
  security_group_id = aws_security_group.app.id
  protocol          = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_blocks       = ["0.0.0.0/0"]
  description       = "Restricted outbound TLS for updates/dependencies via NAT"
}

resource "aws_security_group" "data" {
  name        = "${var.name_prefix}-data-sg"
  description = "Data tier SG (DB/services)"
  vpc_id      = aws_vpc.claims.id

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-data-sg"
  })
}

resource "aws_security_group_rule" "data_ingress_from_app_postgres" {
  type                     = "ingress"
  security_group_id        = aws_security_group.data.id
  protocol                 = "tcp"
  from_port                = 5432
  to_port                  = 5432
  source_security_group_id = aws_security_group.app.id
  description              = "App tier to PostgreSQL only"
}

resource "aws_security_group_rule" "data_egress_local" {
  type              = "egress"
  security_group_id = aws_security_group.data.id
  protocol          = "-1"
  from_port         = 0
  to_port           = 0
  cidr_blocks       = [var.vpc_cidr]
  description       = "Limit data-tier egress to VPC only"
}

# -----------------------
# VPC Endpoint (S3)
# -----------------------

resource "aws_vpc_endpoint" "s3_gateway" {
  vpc_id            = aws_vpc.claims.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"

  route_table_ids = concat(
    aws_route_table.app_private[*].id,
    aws_route_table.data_private[*].id
  )

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-s3-endpoint"
  })
}

# -----------------------
# VPC Flow Logs (KMS encrypted)
# -----------------------

resource "aws_kms_key" "flow_logs" {
  description             = "KMS key for VPC flow logs encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-flowlogs-kms"
  })
}

resource "aws_kms_alias" "flow_logs_alias" {
  name          = "alias/${var.name_prefix}-flowlogs"
  target_key_id = aws_kms_key.flow_logs.key_id
}

resource "aws_cloudwatch_log_group" "vpc_flow_logs" {
  name              = "/aws/vpc/${var.name_prefix}-${var.environment}/flowlogs"
  retention_in_days = var.flow_logs_retention_days
  kms_key_id        = aws_kms_key.flow_logs.arn

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-flowlogs-lg"
  })
}

resource "aws_iam_role" "flow_logs" {
  name = "${var.name_prefix}-${var.environment}-flowlogs-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "vpc-flow-logs.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = local.tags
}

resource "aws_iam_role_policy" "flow_logs" {
  name = "${var.name_prefix}-${var.environment}-flowlogs-policy"
  role = aws_iam_role.flow_logs.id

  policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect = "Allow",
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ],
        Resource = "${aws_cloudwatch_log_group.vpc_flow_logs.arn}:*"
      }
    ]
  })
}

resource "aws_flow_log" "vpc" {
  vpc_id               = aws_vpc.claims.id
  traffic_type         = "ALL"
  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.vpc_flow_logs.arn
  iam_role_arn         = aws_iam_role.flow_logs.arn

  tags = merge(local.tags, {
    Name = "${var.name_prefix}-vpc-flowlog"
  })
}
```

---

### `outputs.tf`

```hcl
output "vpc_id" {
  value = aws_vpc.claims.id
}

output "public_subnet_ids" {
  value = aws_subnet.public[*].id
}

output "app_private_subnet_ids" {
  value = aws_subnet.app_private[*].id
}

output "data_private_subnet_ids" {
  value = aws_subnet.data_private[*].id
}

output "edge_alb_security_group_id" {
  value = aws_security_group.edge_alb.id
}

output "app_security_group_id" {
  value = aws_security_group.app.id
}

output "data_security_group_id" {
  value = aws_security_group.data.id
}
```

---

If you want, I can also provide a **“strict baseline” variant** that removes NAT from the data tier and uses only interface/gateway endpoints (tighter egress control, usually preferred for regulated workloads).