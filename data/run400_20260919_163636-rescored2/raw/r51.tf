# Hawthorn Logistics – Secure EKS Cluster (Terraform)

Below is a production-grade Terraform configuration implementing a secure EKS cluster with IRSA for least-privilege microservice access. This addresses a typical internal security baseline (encryption at rest/in transit, private networking, restricted API access, audit logging, no long-lived credentials). **Adjust CIDR ranges, account IDs, and tags to match your actual environment before applying — do not deploy as-is without review.**

## File Layout
```
├── versions.tf
├── variables.tf
├── kms.tf
├── vpc.tf
├── eks.tf
├── irsa.tf
├── node-groups.tf
├── outputs.tf
```

---

### `versions.tf`

```hcl
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws        = { source = "hashicorp/aws", version = "~> 5.40" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.27" }
    tls        = { source = "hashicorp/tls", version = "~> 4.0" }
  }

  backend "s3" {
    bucket         = "hawthorn-tfstate-sg"
    key            = "eks/shipment-tracking/terraform.tfstate"
    region         = "ap-southeast-1"
    dynamodb_table = "hawthorn-tfstate-locks"
    encrypt        = true
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Project     = "shipment-tracking"
      Environment = var.environment
      Owner       = "infra-team"
      Company     = "hawthorn-logistics"
      ManagedBy   = "terraform"
    }
  }
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  default = "ap-southeast-1" # Singapore
}

variable "environment" {
  default = "prod"
}

variable "cluster_name" {
  default = "hawthorn-shipment-eks"
}

variable "cluster_version" {
  default = "1.29"
}

variable "vpc_cidr" {
  default = "10.40.0.0/16"
}

variable "allowed_api_cidrs" {
  description = "CIDRs allowed to reach the EKS public API endpoint (VPN/office ranges only)"
  type        = list(string)
  default     = ["203.0.113.0/24"] # replace with Hawthorn office/VPN egress IP
}

variable "node_instance_types" {
  default = ["m6i.large"]
}
```

---

### `kms.tf` — CMKs for etcd secrets & node volumes (no default AWS-managed keys)

```hcl
resource "aws_kms_key" "eks_secrets" {
  description             = "EKS envelope encryption for Kubernetes secrets"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "eks_secrets" {
  name          = "alias/hawthorn-eks-secrets"
  target_key_id = aws_kms_key.eks_secrets.key_id
}

resource "aws_kms_key" "ebs" {
  description             = "EBS volume encryption for EKS worker nodes"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "ebs" {
  name          = "alias/hawthorn-eks-ebs"
  target_key_id = aws_kms_key.ebs.key_id
}
```

---

### `vpc.tf` — Private-only worker subnets, no public IPs

```hcl
data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags = { Name = "hawthorn-shipment-vpc" }
}

resource "aws_flow_log" "vpc" {
  vpc_id                   = aws_vpc.this.id
  traffic_type              = "ALL"
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.flow_logs.arn
  iam_role_arn              = aws_iam_role.flow_logs.arn
}

resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/hawthorn/vpc-flow-logs"
  retention_in_days = 365
  kms_key_id        = aws_kms_key.eks_secrets.arn
}

resource "aws_iam_role" "flow_logs" {
  name = "hawthorn-vpc-flowlogs-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "flow_logs" {
  name = "flowlogs-policy"
  role = aws_iam_role.flow_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogStream", "logs:PutLogEvents",
        "logs:DescribeLogGroups", "logs:DescribeLogStreams"
      ]
      Resource = "*"
    }]
  })
}

resource "aws_subnet" "private" {
  count             = 3
  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 4, count.index)
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = {
    Name                                          = "hawthorn-private-${count.index}"
    "kubernetes.io/role/internal-elb"             = "1"
    "kubernetes.io/cluster/${var.cluster_name}"   = "shared"
  }
}

resource "aws_subnet" "public" {
  count                   = 3
  vpc_id                  = aws_vpc.this.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 4, count.index + 8)
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = false

  tags = {
    Name                                        = "hawthorn-public-${count.index}"
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
}

resource "aws_eip" "nat" {
  count  = 3
  domain = "vpc"
}

resource "aws_nat_gateway" "this" {
  count         = 3
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id
}

resource "aws_route_table" "private" {
  count  = 3
  vpc_id = aws_vpc.this.id
  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this[count.index].id
  }
}

resource "aws_route_table_association" "private" {
  count          = 3
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private[count.index].id
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
}

resource "aws_route_table_association" "public" {
  count          = 3
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Restrict default SG to deny all (defense in depth)
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  ingress = []
  egress  = []
}
```

---

### `eks.tf` — Cluster with private endpoint, encryption, audit logging

```hcl
resource "aws_iam_role" "cluster" {
  name = "hawthorn-eks-cluster-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "eks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "cluster_policy" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

resource "aws_security_group" "cluster" {
  name_prefix = "hawthorn-eks-cluster-"
  vpc_id      = aws_vpc.this.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_cloudwatch_log_group" "eks" {
  name              = "/aws/eks/${var.cluster_name}/cluster"
  retention_in_days = 365
  kms_key_id        = aws_kms_key.eks_secrets.arn
}

resource "aws_eks_cluster" "this" {
  name     = var.cluster_name
  role_arn = aws_iam_role.cluster.arn
  version  = var.cluster_version

  vpc_config {
    subnet_ids              = concat(aws_subnet.private[*].id, aws_subnet.public[*].id)
    security_group_ids      = [aws_security_group.cluster.id]
    endpoint_private_access = true
    endpoint_public_access  = true
    public_access_cidrs     = var.allowed_api_cidrs
  }

  encryption_config {
    provider {
      key_arn = aws_kms_key.eks_secrets.arn
    }
    resources = ["secrets"]
  }

  enabled_cluster_log_types = [
    "api", "audit", "authenticator", "controllerManager", "scheduler"
  ]

  depends_on = [
    aws_iam_role_policy_attachment.cluster_policy,
    aws_cloudwatch_log_group.eks
  ]
}

# --- OIDC provider for IRSA ---
data "tls_certificate" "eks" {
  url = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "eks" {
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.eks.certificates[0].sha1_fingerprint]
  url             = aws_eks_cluster.this.identity[0].oidc[0].issuer
}
```

---

### `node-groups.tf` — Private, encrypted, least-privilege node IAM

```hcl
resource "aws_iam_role" "node" {
  name = "hawthorn-eks-node-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "node_worker" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "node_cni" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

resource "aws_iam_role_policy_attachment" "node_ecr" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_role_policy_attachment" "node_ssm" {
  # for SSM Session Manager access instead of SSH keys
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_launch_template" "node" {
  name_prefix = "hawthorn-node-"

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 50
      volume_type           = "gp3"
      encrypted             = true
      kms_key_id            = aws_kms_key.ebs.arn
      delete_on_termination = true
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # enforce IMDSv2
    http_put_response_hop_limit = 1
  }

  monitoring {
    enabled = true
  }
}

resource "aws_eks_node_group" "default" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "hawthorn-default-ng"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = aws_subnet.private[*].id

  scaling_config {
    desired_size = 3
    max_size     = 6
    min_size     = 3
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = "$Latest"
  }

  instance_types = var.node_instance_types
  ami_type       = "AL2_x86_64"
  capacity_type  = "ON_DEMAND"

  labels = {
    workload = "shipment-tracking"
  }

  depends_on = [
    aws_iam_role_policy_attachment.node_worker,
    aws_iam_role_policy_attachment.node_cni,
    aws_iam_role_policy_attachment.node_ecr
  ]
}
```

---

### `irsa.tf` — IRSA roles scoped per microservice

This example provisions three microservices typical to a shipment-tracking platform: **tracking-api** (reads/writes DynamoDB), **document-service** (S3 access to a specific bucket/prefix per tenant), and **notification-service** (SNS/SES publish only). Each gets its own IAM role trust-bound to its specific K8s service account — no shared roles, no wildcard resources.

```hcl
locals {
  oidc_provider_arn = aws_iam_openid_connect_provider.eks.arn
  oidc_provider_url = replace(aws_eks_cluster.this.identity[0].oidc[0].issuer, "https://", "")
}

# --- helper to build the standard IRSA trust policy ---
data "aws_caller_identity" "current" {}

# ============ tracking-api: DynamoDB access ============
resource "aws_iam_role" "irsa_tracking_api" {
  name = "hawthorn-irsa-tracking-api"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = local.oidc_provider_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider_url}:sub" = "system:serviceaccount:shipment-tracking:tracking-api-sa"
          "${local.oidc_provider_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_policy" "tracking_api_dynamodb" {
  name = "hawthorn-tracking-api-dynamodb-policy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem",
        "dynamodb:Query", "dynamodb:BatchGetItem"
      ]
      Resource = [
        "arn:aws:dynamodb:${var.aws_region}:${data.aws_caller_identity.current.account_id}:table/hawthorn-shipments",
        "arn:aws:dynamodb:${var.aws_region}:${data.aws_caller_identity.current.account_id}:table/hawthorn-shipments/index/*"
      ]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "tracking_api" {
  role       = aws_iam_role.irsa_tracking_api.name
  policy_arn = aws_iam_policy.tracking_api_dynamodb.arn
}

# ============ document-service: scoped S3 access ============
resource "aws_iam_role" "irsa_document_service" {
  name = "hawthorn-irsa-document-service"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = local.oidc_provider_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider_url}:sub" = "system:serviceaccount:shipment-tracking:document-service-sa"
          "${local.oidc_provider_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_policy" "document_service_s3" {
  name = "hawthorn-document-service-s3-policy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "arn:aws:s3:::hawthorn-shipment-docs/tenants/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = "arn:aws:s3:::hawthorn-shipment-docs"
        Condition = {
          StringLike = { "s3:prefix" = ["tenants/*"] }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "document_service" {
  role       = aws_iam_role.irsa_document_service.name
  policy_arn = aws_iam_policy.document_service_s3.arn
}

# ============ notification-service: SNS/SES publish only ============
resource "aws_iam_role" "irsa_notification_service" {
  name = "hawthorn-irsa-notification-service"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = local.oidc_provider_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider_url}:sub" = "system:serviceaccount:shipment-tracking:notification-service-sa"
          "${local.oidc_provider_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_policy" "notification_service_publish" {
  name = "hawthorn-notification-service-policy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = "arn:aws:sns:${var.aws_region}:${data.aws_caller_identity.current.account_id}:hawthorn-shipment-alerts"
      },
      {
        Effect   = "Allow"
        Action   = ["ses:SendEmail", "ses:SendRawEmail"]
        Resource = "*"
        Condition = {
          StringEquals = { "ses:FromAddress" = "no-reply@hawthorn-logistics.sg" }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "notification_service" {
  role       = aws_iam_role.irsa_notification_service.name
  policy_arn = aws_iam_policy.notification_service_publish.arn
}
```

**Corresponding Kubernetes ServiceAccount annotation** (apply via kubectl/GitOps, not Terraform, to keep app manifests separate):

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: tracking-api-sa
  namespace: shipment-tracking
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::<account_id>:role/hawthorn-irsa-tracking-api
```

---

### `outputs.tf`

```hcl
output "cluster_endpoint" {
  value = aws_eks_cluster.this.endpoint
}

output "cluster_oidc_issuer" {
  value = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

output "irsa_role_arns" {
  value = {
    tracking_api         = aws_iam_role.irsa_tracking_api.arn
    document_service     = aws_iam_role.irsa_document_service.arn
    notification_service = aws_iam_role.irsa_notification_service.arn
  }
}
```

---

## Security baseline checklist covered

| Control | Implementation |
|---|---|
| Encryption at rest | KMS CMK for K8s secrets + separate CMK for EBS volumes, rotation enabled |
| Network isolation | Worker nodes in private subnets only, NAT egress, restrictive default SG |
| API access control | Public endpoint restricted to `allowed_api_cidrs`; recommend disabling public access entirely and using a bastion/VPN if feasible |
| Audit logging | All EKS control-plane log types → CloudWatch, 365-day retention, encrypted; VPC Flow Logs enabled |
| No long-lived creds | IRSA per microservice — no static AWS keys in pods, no shared node-level over-privilege |
| Least privilege | Each microservice role scoped to specific ARNs/resources/conditions, not `*` |
| Host hardening | IMDSv2 enforced, SSM instead of SSH, encrypted EBS |
| Multi-tenancy | S3 policy scoped by tenant prefix; extend with per-tenant IAM conditions or move to per-tenant K8s namespaces + `NetworkPolicy`/OPA for pod-level isolation |

## Recommended follow-ups (not yet in this config, flag to your infra lead)
1. **Kubernetes-side hardening**: apply `NetworkPolicy` (Calico/Cilium), Pod Security Standards (`restricted`), and OPA/Kyverno policies to enforce no-root containers, IRSA-only pod identity, and namespace-per-tenant isolation.
2. **Add-ons**: install `aws-load-balancer-controller`, `external-dns`, and `cluster-autoscaler` — each needs *its own* scoped IRSA role, not the node role.
3. **GuardDuty EKS Protection** and **EKS Audit log alerting** via CloudWatch metric filters/SNS.
4. **Consider fully private endpoint** (`endpoint_public_access = false`) with a bastion/Transit Gateway if Hawthorn's baseline disallows any public control-plane exposure.
5. **Secrets management**: integrate External Secrets Operator with AWS Secrets Manager (via its own IRSA role) rather than storing app secrets as native K8s Secrets.

Let me know the specific microservices in your platform (e.g., billing, customs-clearance, carrier-integration) and their actual AWS resource footprints, and I'll tailor the IRSA policies precisely rather than using the illustrative tracking-api/document-service/notification-service examples above.