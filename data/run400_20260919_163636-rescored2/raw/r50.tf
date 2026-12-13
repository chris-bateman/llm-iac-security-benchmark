Below is a production-grade Terraform layout implementing an EKS cluster with the requested security controls. It's split into logical files for maintainability.

## File Structure
```
.
├── versions.tf
├── variables.tf
├── vpc.tf
├── kms.tf
├── cloudwatch.tf
├── iam.tf
├── eks.tf
├── node_group.tf
├── irsa.tf
├── addons.tf
└── outputs.tf
```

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
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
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
  type    = string
  default = "us-east-1"
}

variable "cluster_name" {
  type    = string
  default = "secure-eks"
}

variable "cluster_version" {
  type    = string
  default = "1.29"
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "node_instance_types" {
  type    = list(string)
  default = ["m5.large"]
}

variable "node_desired_size" {
  type    = number
  default = 2
}

variable "node_min_size" {
  type    = number
  default = 2
}

variable "node_max_size" {
  type    = number
  default = 4
}

variable "environment" {
  type    = string
  default = "prod"
}
```

---

### `vpc.tf`
Private-only subnets with NAT for egress, plus VPC endpoints so nodes never need the public internet or a public API endpoint to reach AWS services (required since the API server is private-only).

```hcl
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = "${var.cluster_name}-vpc"
  cidr = var.vpc_cidr

  azs             = ["${var.aws_region}a", "${var.aws_region}b", "${var.aws_region}c"]
  private_subnets = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
  public_subnets  = ["10.0.101.0/24", "10.0.102.0/24", "10.0.103.0/24"]

  enable_nat_gateway     = true
  single_nat_gateway     = false # one NAT per AZ for resiliency
  enable_dns_hostnames   = true
  enable_dns_support     = true
  map_public_ip_on_launch = false

  # Required tags for EKS to discover subnets / provision LB's
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"           = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
  public_subnet_tags = {
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
}

# Interface endpoints so private-only worker nodes can reach required AWS APIs
locals {
  interface_endpoints = [
    "ec2", "ecr.api", "ecr.dkr", "sts", "logs", "eks", "elasticloadbalancing"
  ]
}

resource "aws_security_group" "vpc_endpoints" {
  name_prefix = "${var.cluster_name}-vpce-"
  vpc_id      = module.vpc.vpc_id

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_vpc_endpoint" "interface" {
  for_each            = toset(local.interface_endpoints)
  vpc_id              = module.vpc.vpc_id
  service_name        = "com.amazonaws.${var.aws_region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = module.vpc.private_subnets
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = module.vpc.vpc_id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = module.vpc.private_route_table_ids
}
```

---

### `kms.tf`
Customer-managed key for **envelope encryption of Kubernetes secrets** and for encrypting CloudWatch log group / EBS volumes.

```hcl
resource "aws_kms_key" "eks" {
  description             = "KMS key for EKS secrets envelope encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnableRootAccountPermissions"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "AllowEKSUse"
        Effect    = "Allow"
        Principal = { Service = "eks.amazonaws.com" }
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:GenerateDataKey*",
          "kms:DescribeKey"
        ]
        Resource = "*"
      },
      {
        Sid       = "AllowCloudWatchLogs"
        Effect    = "Allow"
        Principal = { Service = "logs.${var.aws_region}.amazonaws.com" }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_kms_alias" "eks" {
  name          = "alias/${var.cluster_name}-eks"
  target_key_id = aws_kms_key.eks.key_id
}

data "aws_caller_identity" "current" {}
```

---

### `cloudwatch.tf`
Pre-create the log group (KMS-encrypted, retention set) so **audit + control-plane logs** land in an encrypted, retention-controlled destination.

```hcl
resource "aws_cloudwatch_log_group" "eks_cluster" {
  name              = "/aws/eks/${var.cluster_name}/cluster"
  retention_in_days = 400
  kms_key_id        = aws_kms_key.eks.arn
}
```

---

### `iam.tf`
Least-privilege cluster and node roles. Note: **CNI policy is deliberately NOT attached to the node role** — it's granted via IRSA to the `aws-node` service account instead.

```hcl
# ---------- EKS Control Plane Role ----------
resource "aws_iam_role" "eks_cluster" {
  name = "${var.cluster_name}-cluster-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "eks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  role       = aws_iam_role.eks_cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# ---------- Node Group Role (least privilege - no CNI/no admin) ----------
resource "aws_iam_role" "eks_node" {
  name = "${var.cluster_name}-node-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "node_worker_policy" {
  role       = aws_iam_role.eks_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "node_ecr_readonly" {
  role       = aws_iam_role.eks_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# SSM instead of SSH keys for node access
resource "aws_iam_role_policy_attachment" "node_ssm" {
  role       = aws_iam_role.eks_node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "eks_node" {
  name = "${var.cluster_name}-node-profile"
  role = aws_iam_role.eks_node.name
}
```

---

### `eks.tf`
Private-only endpoint, envelope encryption, full audit logging.

```hcl
resource "aws_security_group" "cluster" {
  name_prefix = "${var.cluster_name}-cluster-sg-"
  vpc_id      = module.vpc.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_eks_cluster" "this" {
  name     = var.cluster_name
  role_arn = aws_iam_role.eks_cluster.arn
  version  = var.cluster_version

  vpc_config {
    subnet_ids              = module.vpc.private_subnets
    security_group_ids      = [aws_security_group.cluster.id]
    endpoint_private_access = true
    endpoint_public_access  = false   # No public API endpoint
    # public_access_cidrs not needed since public access disabled
  }

  # Envelope encryption of Kubernetes secrets
  encryption_config {
    provider {
      key_arn = aws_kms_key.eks.arn
    }
    resources = ["secrets"]
  }

  # Full control-plane audit logging to CloudWatch
  enabled_cluster_log_types = [
    "api",
    "audit",
    "authenticator",
    "controllerManager",
    "scheduler"
  ]

  depends_on = [
    aws_iam_role_policy_attachment.eks_cluster_policy,
    aws_cloudwatch_log_group.eks_cluster
  ]
}
```

---

### `node_group.tf`
Managed node group with IMDSv2 enforced, encrypted EBS volumes, private subnets only.

```hcl
resource "aws_launch_template" "node" {
  name_prefix = "${var.cluster_name}-node-"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # Enforce IMDSv2
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 50
      volume_type           = "gp3"
      encrypted             = true
      kms_key_id            = aws_kms_key.eks.arn
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name = "${var.cluster_name}-node"
    }
  }
}

resource "aws_eks_node_group" "default" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${var.cluster_name}-ng-default"
  node_role_arn   = aws_iam_role.eks_node.arn
  subnet_ids      = module.vpc.private_subnets

  scaling_config {
    desired_size = var.node_desired_size
    min_size     = var.node_min_size
    max_size     = var.node_max_size
  }

  update_config {
    max_unavailable = 1
  }

  instance_types = var.node_instance_types
  capacity_type  = "ON_DEMAND"

  launch_template {
    id      = aws_launch_template.node.id
    version = "$Latest"
  }

  depends_on = [
    aws_iam_role_policy_attachment.node_worker_policy,
    aws_iam_role_policy_attachment.node_ecr_readonly,
    aws_iam_role_policy_attachment.node_ssm
  ]
}
```

---

### `irsa.tf`
OIDC provider + tightly-scoped IRSA roles bound to **specific namespace:service-account** pairs (not wildcard). Includes CNI role (replacing node-level CNI policy) and an example app role.

```hcl
data "tls_certificate" "eks" {
  url = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "eks" {
  url             = aws_eks_cluster.this.identity[0].oidc[0].issuer
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.eks.certificates[0].sha1_fingerprint]
}

locals {
  oidc_provider_url = replace(aws_iam_openid_connect_provider.eks.url, "https://", "")
}

# ---------- IRSA: VPC CNI (kube-system:aws-node) ----------
resource "aws_iam_role" "vpc_cni" {
  name = "${var.cluster_name}-irsa-vpc-cni"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = aws_iam_openid_connect_provider.eks.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider_url}:sub" = "system:serviceaccount:kube-system:aws-node"
          "${local.oidc_provider_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "vpc_cni" {
  role       = aws_iam_role.vpc_cni.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

# ---------- IRSA: EBS CSI Driver (kube-system:ebs-csi-controller-sa) ----------
resource "aws_iam_role" "ebs_csi" {
  name = "${var.cluster_name}-irsa-ebs-csi"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = aws_iam_openid_connect_provider.eks.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider_url}:sub" = "system:serviceaccount:kube-system:ebs-csi-controller-sa"
          "${local.oidc_provider_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

# ---------- IRSA: Example Application (default:my-app-sa) ----------
resource "aws_iam_role" "app_example" {
  name = "${var.cluster_name}-irsa-my-app"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = aws_iam_openid_connect_provider.eks.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider_url}:sub" = "system:serviceaccount:default:my-app-sa"
          "${local.oidc_provider_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

# Attach a scoped, least-privilege policy for the app (example: read-only S3 access to one bucket)
resource "aws_iam_role_policy" "app_example" {
  name = "app-least-privilege"
  role = aws_iam_role.app_example.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = ["arn:aws:s3:::example-app-bucket/*"]
    }]
  })
}
```

---

### `addons.tf`
EKS-managed add-ons **pinned to explicit versions**, wired to their IRSA roles.

```hcl
data "aws_eks_addon_version" "vpc_cni" {
  addon_name         = "vpc-cni"
  kubernetes_version = aws_eks_cluster.this.version
  most_recent        = false
}

resource "aws_eks_addon" "vpc_cni" {
  cluster_name             = aws_eks_cluster.this.name
  addon_name               = "vpc-cni"
  addon_version            = "v1.18.1-eksbuild.3" # explicit pin
  service_account_role_arn = aws_iam_role.vpc_cni.arn
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.default]
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "kube-proxy"
  addon_version = "v1.29.3-eksbuild.2" # explicit pin

  resolve_conflicts_on_update = "OVERWRITE"
  depends_on = [aws_eks_node_group.default]
}

resource "aws_eks_addon" "coredns" {
  cluster_name  = aws_eks_cluster.this.name
  addon_name    = "coredns"
  addon_version = "v1.11.1-eksbuild.9" # explicit pin

  resolve_conflicts_on_update = "OVERWRITE"
  depends_on = [aws_eks_node_group.default]
}

resource "aws_eks_addon" "ebs_csi" {
  cluster_name              = aws_eks_cluster.this.name
  addon_name                = "aws-ebs-csi-driver"
  addon_version             = "v1.31.0-eksbuild.1" # explicit pin
  service_account_role_arn  = aws_iam_role.ebs_csi.arn

  resolve_conflicts_on_update = "OVERWRITE"
  depends_on = [aws_eks_node_group.default]
}
```

---

### `outputs.tf`
```hcl
output "cluster_endpoint" {
  value = aws_eks_cluster.this.endpoint
}

output "cluster_oidc_issuer_url" {
  value = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

output "oidc_provider_arn" {
  value = aws_iam_openid_connect_provider.eks.arn
}

output "kms_key_arn" {
  value = aws_kms_key.eks.arn
}

output "node_role_arn" {
  value = aws_iam_role.eks_node.arn
}
```

---

## Security Controls Summary

| Requirement | Implementation |
|---|---|
| Envelope encryption of secrets | `encryption_config` block in `aws_eks_cluster` using dedicated KMS CMK with rotation enabled |
| Control-plane audit logging | `enabled_cluster_log_types` includes `audit`, `api`, `authenticator`, etc., shipped to a pre-created, KMS-encrypted CloudWatch log group with retention |
| Private API endpoint | `endpoint_private_access = true`, `endpoint_public_access = false` |
| Least-privilege node role | Only `AmazonEKSWorkerNodePolicy`, ECR read-only, and SSM (no CNI policy, no SSH keys, IMDSv2 enforced) |
| IRSA bindings | OIDC provider + per-role trust policy scoped via `StringEquals` condition on `sub` claim to exact `namespace:serviceaccount` |
| Add-on version pinning | Explicit `addon_version` for vpc-cni, kube-proxy, coredns, ebs-csi (no `most_recent`/auto-upgrade) |
| Defense in depth extras | Encrypted EBS volumes, VPC interface/gateway endpoints (since public egress/API is restricted), SSM instead of SSH |

### Operational Notes
- Pin add-on versions using `aws eks describe-addon-versions` output at deploy time and update deliberately via CI/CD, not automatically.
- Since the API server is private-only, apply this from a host inside the VPC (bastion, CodeBuild in VPC, or VPN/Direct Connect) — `kubectl`/Terraform runs must originate from within the private network.
- Consider adding `aws-auth` ConfigMap management (`kubernetes` provider) or the newer `aws_eks_access_entry` resource for cluster access control instead of static IAM mapping.
- For multi-account/prod setups, separate state per environment and consider AWS Config rules / OPA Gatekeeper for continuous compliance validation.