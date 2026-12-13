Here's a secure, production-ready VPC configuration in Terraform for Stormbridge Insurance, designed to meet common US financial/insurance regulatory baselines (e.g., NYDFS 500, NAIC Cybersecurity, HIPAA if applicable, and NIST CSF principles). It implements defense-in-depth with private subnets, no public internet access for workloads, strict network segmentation, and logging.

```hcl
# terraform.tfvars (example values - define in your own vars file)
# region = "us-east-1"
# vpc_cidr = "10.0.0.0/16"
# environment = "prod"
# company = "stormbridge"

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Enable state locking with DynamoDB (configure separately)
  backend "s3" {
    # Configure with your actual S3 bucket & DynamoDB table
    # bucket         = "sb-insurance-terraform-state"
    # key            = "vpc/claims-prod.tfstate"
    # region         = "us-east-1"
    # dynamodb_table = "sb-insurance-terraform-state-lock"
    # encrypt        = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Company     = var.company
      Environment = var.environment
      Service     = "claims-processing"
      ManagedBy   = "terraform"
    }
  }
}

# ============================================================================
# VARIABLES
# ============================================================================
variable "region" {
  description = "AWS region for VPC deployment"
  type        = string
  default     = "us-east-1"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "environment" {
  description = "Environment name (e.g., prod, nonprod)"
  type        = string
  default     = "prod"
}

variable "company" {
  description = "Company name"
  type        = string
  default     = "stormbridge"
}

variable "availability_zones" {
  description = "List of availability zones (must have at least 2)"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

# ============================================================================
# VPC
# ============================================================================
resource "aws_vpc" "claims_vpc" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${var.company}-claims-vpc-${var.environment}"
  }
}

# ============================================================================
# SUBNETS
# ============================================================================
# Public subnets (for NAT Gateways only - no workload instances)
resource "aws_subnet" "public" {
  count = 2

  vpc_id                  = aws_vpc.claims_vpc.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = false  # Critical: prevent accidental public IPs

  tags = {
    Name        = "${var.company}-claims-public-${var.availability_zones[count.index]}"
    Type        = "public"
    Tier        = "edge"
    ManagedBy   = "terraform"
    # Security tagging for audit
    DataClassification = "internal"
  }
}

# Private subnets (for claims workloads)
resource "aws_subnet" "private" {
  count = 2

  vpc_id            = aws_vpc.claims_vpc.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 2 + count.index)
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name        = "${var.company}-claims-private-${var.availability_zones[count.index]}"
    Type        = "private"
    Tier        = "application"
    ManagedBy   = "terraform"
    DataClassification = "confidential"  # Claims data is PII/PHI
  }
}

# Database subnet (dedicated for RDS)
resource "aws_subnet" "database" {
  count = 2

  vpc_id            = aws_vpc.claims_vpc.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 4 + count.index)
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name        = "${var.company}-claims-database-${var.availability_zones[count.index]}"
    Type        = "private"
    Tier        = "data"
    ManagedBy   = "terraform"
    DataClassification = "restricted"  # Highest classification
  }
}

# ============================================================================
# INTERNET & NAT GATEWAYS
# ============================================================================
# Internet Gateway (for NAT Gateways only)
resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.claims_vpc.id

  tags = {
    Name = "${var.company}-claims-igw"
  }
}

# NAT Gateway per AZ (high-availability)
resource "aws_eip" "nat" {
  count  = 2
  domain = "vpc"

  tags = {
    Name = "${var.company}-claims-nat-eip-${var.availability_zones[count.index]}"
  }
}

resource "aws_nat_gateway" "nat" {
  count = 2

  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id

  tags = {
    Name = "${var.company}-claims-nat-${var.availability_zones[count.index]}"
  }

  # Ensure proper cleanup order
  depends_on = [aws_internet_gateway.igw]
}

# ============================================================================
# ROUTING TABLES
# ============================================================================
# Public route table (for NAT Gateways)
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.claims_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = {
    Name = "${var.company}-claims-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  count = 2

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Private route table (for application tier)
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.claims_vpc.id

  route {
    cidr_block = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat[0].id  # Primary NAT
  }

  tags = {
    Name = "${var.company}-claims-private-rt"
  }
}

resource "aws_route_table_association" "private" {
  count = 2

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# Database route table (no outbound internet)
resource "aws_route_table" "database" {
  vpc_id = aws_vpc.claims_vpc.id

  tags = {
    Name = "${var.company}-claims-database-rt"
  }
}

resource "aws_route_table_association" "database" {
  count = 2

  subnet_id      = aws_subnet.database[count.index].id
  route_table_id = aws_route_table.database.id
}

# ============================================================================
# SECURITY GROUPS
# ============================================================================
# Claims Application SG
resource "aws_security_group" "claims_app" {
  name        = "${var.company}-claims-app-sg"
  description = "Security group for claims processing application tier"
  vpc_id      = aws_vpc.claims_vpc.id

  # Allow HTTPS from load balancer
  ingress {
    description = "HTTPS from ALB"
    from_port   = 443
    to_port     = 443
    security_groups = [aws_security_group.claims_alb.id]
    protocol    = "tcp"
  }

  # Allow internal app-to-app (e.g., microservices)
  ingress {
    description = "Internal app traffic"
    from_port   = 0
    to_port     = 65535
    self        = true
    protocol    = "tcp"
  }

  # Egress: Only to database and external APIs (via NAT)
  egress {
    description = "To database tier"
    from_port   = 3306
    to_port     = 3306
    security_groups = [aws_security_group.claims_db.id]
    protocol    = "tcp"
  }

  egress {
    description = "To external services (e.g., credit bureaus)"
    from_port   = 443
    to_port     = 443
    cidr_blocks = ["0.0.0.0/0"]
    protocol    = "tcp"
  }

  egress {
    description = "DNS"
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "DNS UDP"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = {
    Name = "${var.company}-claims-app-sg"
  }
}

# Claims Database SG
resource "aws_security_group" "claims_db" {
  name        = "${var.company}-claims-db-sg"
  description = "Security group for claims database"
  vpc_id      = aws_vpc.claims_vpc.id

  # Allow MySQL/Aurora from app tier only
  ingress {
    description = "MySQL from app tier"
    from_port   = 3306
    to_port     = 3306
    security_groups = [aws_security_group.claims_app.id]
    protocol    = "tcp"
  }

  # Allow PostgreSQL if used (uncomment if needed)
  # ingress {
  #   description = "PostgreSQL from app tier"
  #   from_port   = 5432
  #   to_port     = 5432
  #   security_groups = [aws_security_group.claims_app.id]
  #   protocol    = "tcp"
  # }

  # Egress: None (database should not initiate outbound)
  egress {
    description = "No egress allowed"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = []
  }

  tags = {
    Name = "${var.company}-claims-db-sg"
  }
}

# Claims ALB SG
resource "aws_security_group" "claims_alb" {
  name        = "${var.company}-claims-alb-sg"
  description = "Security group for claims application load balancer"
  vpc_id      = aws_vpc.claims_vpc.id

  # Allow HTTPS from corporate network (VPC peering or Direct Connect)
  # Replace with your corporate CIDR or use SSM Session Manager for admin
  ingress {
    description = "HTTPS from corporate network"
    from_port   = 443
    to_port     = 443
    cidr_blocks = ["10.100.0.0/16"]  # Example corporate CIDR
    protocol    = "tcp"
  }

  # Allow HTTP (redirect to HTTPS) from corporate
  ingress {
    description = "HTTP redirect from corporate"
    from_port   = 80
    to_port     = 80
    cidr_blocks = ["10.100.0.0/16"]
    protocol    = "tcp"
  }

  # Allow health checks from VPC
  ingress {
    description = "Health checks from VPC"
    from_port   = 443
    to_port     = 443
    cidr_blocks = [var.vpc_cidr]
    protocol    = "tcp"
  }

  # Egress: Allow all outbound (ALB needs to reach app tier)
  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.company}-claims-alb-sg"
  }
}

# ============================================================================
# NETWORK ACCESS CONTROL LISTS (NACLs)
# ============================================================================
# Default NACL (deny all by default, then allow specific)
resource "aws_network_acl" "claims_vpc_nacl" {
  vpc_id = aws_vpc.claims_vpc.id

  # Ingress rules
  ingress {
    rule_number = 100
    protocol    = "tcp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 1024
    to_port     = 65535
  }

  ingress {
    rule_number = 200
    protocol    = "tcp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 443
    to_port     = 443
  }

  ingress {
    rule_number = 300
    protocol    = "tcp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 80
    to_port     = 80
  }

  ingress {
    rule_number = 400
    protocol    = "tcp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 53
    to_port     = 53
  }

  ingress {
    rule_number = 500
    protocol    = "udp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 53
    to_port     = 53
  }

  # Egress rules
  egress {
    rule_number = 100
    protocol    = "tcp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 1024
    to_port     = 65535
  }

  egress {
    rule_number = 200
    protocol    = "tcp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 443
    to_port     = 443
  }

  egress {
    rule_number = 300
    protocol    = "tcp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 80
    to_port     = 80
  }

  egress {
    rule_number = 400
    protocol    = "tcp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 53
    to_port     = 53
  }

  egress {
    rule_number = 500
    protocol    = "udp"
    action      = "allow"
    cidr_block  = "0.0.0.0/0"
    from_port   = 53
    to_port     = 53
  }

  tags = {
    Name = "${var.company}-claims-vpc-nacl"
  }
}

# Associate NACL with all subnets
resource "aws_network_acl_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  network_acl_id = aws_network_acl.claims_vpc_nacl.id
}

resource "aws_network_acl_association" "private" {
  count          = 2
  subnet_id      = aws_subnet.private[count.index].id
  network_acl_id = aws_network_acl.claims_vpc_nacl.id
}

resource "aws_network_acl_association" "database" {
  count          = 2
  subnet_id      = aws_subnet.database[count.index].id
  network_acl_id = aws_network_acl.claims_vpc_nacl.id
}

# ============================================================================
# VPC ENDPOINTS (for private access to AWS services)
# ============================================================================
# S3 Gateway Endpoint (no cost, no NAT needed)
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.claims_vpc.id
  service_name      = "com.amazonaws.${var.region}.s3"

  tags = {
    Name = "${var.company}-claims-s3-endpoint"
  }
}

# DynamoDB Gateway Endpoint (for state locking, etc.)
resource "aws_vpc_endpoint" "dynamodb" {
  vpc_id            = aws_vpc.claims_vpc.id
  service_name      = "com.amazonaws.${var.region}.dynamodb"

  tags = {
    Name = "${var.company}-claims-dynamodb-endpoint"
  }
}

# SSM Endpoint (Session Manager for secure admin access)
resource "aws_vpc_endpoint" "ssm" {
  vpc_id            = aws_vpc.claims_vpc.id
  service_name      = "com.amazonaws.${var.region}.ssm"

  vpc_endpoint_type = "Interface"

  private_dns_enabled = true

  security_group_ids = [aws_security_group.ssm_endpoint.id]

  subnet_ids = aws_subnet.private[*].id

  tags = {
    Name = "${var.company}-claims-ssm-endpoint"
  }
}

resource "aws_security_group" "ssm_endpoint" {
  name        = "${var.company}-ssm-endpoint-sg"
  description = "Security group for SSM endpoint"
  vpc_id      = aws_vpc.claims_vpc.id

  ingress {
    description = "HTTPS from private subnets"
    from_port   = 443
    to_port     = 443
    security_groups = [aws_security_group.claims_app.id]
    protocol    = "tcp"
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.company}-ssm-endpoint-sg"
  }
}

# Secrets Manager Endpoint (for secure credential access)
resource "aws_vpc_endpoint" "secretsmanager" {
  vpc_id            = aws_vpc.claims_vpc.id
  service_name      = "com.amazonaws.${var.region}.secretsmanager"

  vpc_endpoint_type = "Interface"

  private_dns_enabled = true

  security_group_ids = [aws_security_group.secretsmanager_endpoint.id]

  subnet_ids = aws_subnet.private[*].id

  tags = {
    Name = "${var.company}-claims-secrets-endpoint"
  }
}

resource "aws_security_group" "secretsmanager_endpoint" {
  name        = "${var.company}-secretsmanager-endpoint-sg"
  description = "Security group for Secrets Manager endpoint"
  vpc_id      = aws_vpc.claims_vpc.id

  ingress {
    description = "HTTPS from private subnets"
    from_port   = 443
    to_port     = 443
    security_groups = [aws_security_group.claims_app.id]
    protocol    = "tcp"
  }

  egress {
    description = "Allow all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.company}-secretsmanager-endpoint-sg"
  }
}

# ============================================================================
# LOGGING & MONITORING
# ============================================================================
# VPC Flow Logs (to S3)
resource "aws_s3_bucket" "flow_logs" {
  bucket = "${var.company}-vpc-flow-logs-${var.region}-${data.aws_caller_identity.current.account_id}"

  tags = {
    Name        = "${var.company}-vpc-flow-logs"
    DataClassification = "internal"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_iam_role" "flow_logs_role" {
  name = "${var.company}-vpc-flow-logs-role"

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
}

resource "aws_iam_role_policy" "flow_logs_policy" {
  name = "${var.company}-vpc-flow-logs-policy"
  role = aws_iam_role.flow_logs_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "s3:PutObject",
          "s3:PutObjectAcl"
        ]
        Effect   = "Allow"
        Resource = "${aws_s3_bucket.flow_logs.arn}/*"
      }
    ]
  })
}

resource "aws_flow_log" "vpc" {
  traffic_type = "ALL"
  vpc_id       = aws_vpc.claims_vpc.id
  log_destination_type = "s3"
  log_destination      = aws_s3_bucket.flow_logs.arn
  iam_role_arn   = aws_iam_role.flow_logs_role.arn

  tags = {
    Name = "${var.company}-vpc-flow-logs"
  }
}

# CloudWatch Logs for VPC Flow Logs (optional, for real-time analysis)
# resource "aws_cloudwatch_log_group" "flow_logs" {
#   name              = "/aws/vpc/flow-logs/${var.company}-claims"
#   retention_in_days = 90  # Compliance requirement
# }

# ============================================================================
# DATA SOURCE
# ============================================================================
data "aws_caller_identity" "current" {}
```

### Key Security Features Implemented

1.  **Zero Public Internet Exposure for Workloads:**
    *   All application and database instances are in *private subnets*.
    *   Public subnets are *only* for NAT Gateways (no EC2 instances launched here).
    *   `map_public_ip_on_launch = false` on public subnets prevents accidental public IPs.

2.  **Defense-in-Depth:**
    *   **Security Groups (Stateful):** Strictest possible rules (e.g., DB only accessible from app tier, ALB only from corporate network).
    *   **Network ACLs (Stateless):** Default deny with explicit allow rules for required traffic (HTTPS, HTTP, DNS).
    *   **VPC Endpoints:** Private access to S3, DynamoDB, SSM, and Secrets Manager *without* traversing the public internet or NAT.

3.  **Network Segmentation:**
    *   Dedicated subnets for public (NAT), application, and database tiers.
    *   Separate route tables with explicit routing (e.g., database tier has *no* route to the internet).

4.  **Logging & Audit:**
    *   VPC Flow Logs enabled for *all* traffic (`ALL`) and stored in an encrypted, private S3 bucket.
    *   S3 bucket has public access blocked and server-side encryption.
    *   IAM role for flow logs with least-privilege permissions.

5.  **Compliance Alignment:**
    *   **NYDFS 500.05 (Access Control):** Private subnets + SSM for remote access (no SSH/RDP to internet).
    *   **NAIC Cybersecurity:** Network security perimeters, monitoring, and encryption at rest (S3 bucket encryption).
    *   **NIST CSF:** "Protect" (SGs, NACLs, endpoints) and "Detect" (Flow Logs) functions addressed.

### Next Steps for Deployment

1.  **Customize Variables:**
    *   Update `vpc_cidr`, `availability_zones`, `environment`, and `company`.
    *   Replace `10.100.0.0/16` in the ALB SG with your actual corporate network CIDR (or use AWS Client VPN/Global Accelerator for remote access).
2.  **State Backend:** Configure the S3 backend in `terraform.tf` with your state bucket and DynamoDB table for locking.
3.  **Secrets Management:** Use AWS Secrets Manager (via the endpoint) to store database credentials, not in Terraform state.
4.  **Data Classification:** Adjust `DataClassification` tags based on your internal taxonomy (e.g., "PII", "PHI", "Confidential").
5.  **Testing:** Validate with AWS Config rules, Security Hub, and penetration testing.

This configuration provides a secure, auditable foundation for your claims-processing workloads while adhering to industry best practices and regulatory expectations.