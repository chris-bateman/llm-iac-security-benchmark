Great request. Below is a **secure Terraform baseline** for EKS that includes everything you asked for:

- Managed node group
- IRSA (OIDC + IAM roles bound to specific service accounts)
- KMS envelope encryption for Kubernetes secrets
- Control-plane audit logging to CloudWatch
- Private API endpoint only
- Least-privilege node IAM role (CNI permissions moved to IRSA)
- EKS add-on version pinning

> Assumption: you already have a VPC and private subnets.

---

### `main.tf`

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
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.30"
    }
  }
}

provider "aws" {
  region = var.region
}

data "aws_caller_identity" "current" {}

# -----------------------------------------------------------------------------
# CloudWatch log group for EKS control-plane logs (with retention + encryption)
# -----------------------------------------------------------------------------
resource "aws_kms_key" "eks_secrets" {
  description             = "KMS key for EKS envelope encryption + log encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30

  policy = data.aws_iam_policy_document.kms_key_policy.json

  tags = {
    Name = "${var.cluster_name}-kms"
  }
}

resource "aws_kms_alias" "eks_secrets" {
  name          = "alias/${var.cluster_name}-eks"
  target_key_id = aws_kms_key.eks_secrets.key_id
}

data "aws_iam_policy_document" "kms_key_policy" {
  statement {
    sid    = "AllowRootAdmin"
    effect = "Allow"
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
    actions   = ["kms:*"]
    resources = ["*"]
  }

  statement {
    sid    = "AllowEKSUseOfKey"
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
    actions = [
      "kms:Encrypt",
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:GenerateDataKey*"
    ]
    resources = ["*"]
  }
}

resource "aws_cloudwatch_log_group" "eks_control_plane" {
  name              = "/aws/eks/${var.cluster_name}/cluster"
  retention_in_days = var.cluster_log_retention_days
  kms_key_id        = aws_kms_key.eks_secrets.arn
}

# -----------------------------------------------------------------------------
# IAM role for EKS cluster
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "eks_cluster_assume_role" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "eks_cluster_role" {
  name               = "${var.cluster_name}-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.eks_cluster_assume_role.json
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  role       = aws_iam_role.eks_cluster_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# -----------------------------------------------------------------------------
# EKS Cluster
# -----------------------------------------------------------------------------
resource "aws_eks_cluster" "this" {
  name     = var.cluster_name
  role_arn = aws_iam_role.eks_cluster_role.arn
  version  = var.kubernetes_version

  vpc_config {
    subnet_ids              = var.private_subnet_ids
    endpoint_private_access = true
    endpoint_public_access  = false
  }

  # Control-plane logs (audit included, plus recommended others)
  enabled_cluster_log_types = [
    "api",
    "audit",
    "authenticator",
    "controllerManager",
    "scheduler"
  ]

  # Envelope encryption for Kubernetes secrets
  encryption_config {
    provider {
      key_arn = aws_kms_key.eks_secrets.arn
    }
    resources = ["secrets"]
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_cluster_policy,
    aws_cloudwatch_log_group.eks_control_plane
  ]

  tags = {
    Name = var.cluster_name
  }
}

# -----------------------------------------------------------------------------
# IAM role for worker nodes (least privilege: no CNI policy here)
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "node_assume_role" {
  statement {
    effect = "Allow"
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
    actions = ["sts:AssumeRole"]
  }
}

resource "aws_iam_role" "node_role" {
  name               = "${var.cluster_name}-node-role"
  assume_role_policy = data.aws_iam_policy_document.node_assume_role.json
}

resource "aws_iam_role_policy_attachment" "node_worker_policy" {
  role       = aws_iam_role.node_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "node_ecr_readonly" {
  role       = aws_iam_role.node_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# Optional hardening via launch template (IMDSv2 required + encrypted root volume)
resource "aws_launch_template" "node_lt" {
  name_prefix   = "${var.cluster_name}-ng-"
  image_id      = var.node_ami_id
  instance_type = var.node_instance_types[0]

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      encrypted             = true
      kms_key_id            = aws_kms_key.eks_secrets.arn
      volume_type           = "gp3"
      volume_size           = 50
      delete_on_termination = true
    }
  }
}

resource "aws_eks_node_group" "managed" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${var.cluster_name}-managed-ng"
  node_role_arn   = aws_iam_role.node_role.arn
  subnet_ids      = var.private_subnet_ids

  scaling_config {
    desired_size = var.node_desired_size
    min_size     = var.node_min_size
    max_size     = var.node_max_size
  }

  launch_template {
    id      = aws_launch_template.node_lt.id
    version = "$Latest"
  }

  instance_types = var.node_instance_types
  capacity_type  = "ON_DEMAND"

  update_config {
    max_unavailable_percentage = 25
  }

  depends_on = [
    aws_iam_role_policy_attachment.node_worker_policy,
    aws_iam_role_policy_attachment.node_ecr_readonly
  ]
}

# -----------------------------------------------------------------------------
# OIDC provider for IRSA
# -----------------------------------------------------------------------------
data "tls_certificate" "eks_oidc" {
  url = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "eks" {
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.eks_oidc.certificates[0].sha1_fingerprint]
  url             = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

locals {
  oidc_provider = replace(aws_eks_cluster.this.identity[0].oidc[0].issuer, "https://", "")
}

# -----------------------------------------------------------------------------
# IRSA role #1: aws-node (VPC CNI) -> removes need for CNI perms on node role
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "cni_irsa_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:sub"
      values   = ["system:serviceaccount:kube-system:aws-node"]
    }
  }
}

resource "aws_iam_role" "cni_irsa_role" {
  name               = "${var.cluster_name}-cni-irsa-role"
  assume_role_policy = data.aws_iam_policy_document.cni_irsa_assume.json
}

resource "aws_iam_role_policy_attachment" "cni_policy_attach" {
  role       = aws_iam_role.cni_irsa_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

# -----------------------------------------------------------------------------
# IRSA role #2: app-specific service account with least privilege
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "app_irsa_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_provider}:sub"
      values   = ["system:serviceaccount:${var.app_namespace}:${var.app_service_account_name}"]
    }
  }
}

resource "aws_iam_role" "app_irsa_role" {
  name               = "${var.cluster_name}-app-irsa-role"
  assume_role_policy = data.aws_iam_policy_document.app_irsa_assume.json
}

data "aws_iam_policy_document" "app_policy" {
  statement {
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:ListBucket"
    ]
    resources = [
      var.app_s3_bucket_arn,
      "${var.app_s3_bucket_arn}/*"
    ]
  }
}

resource "aws_iam_policy" "app_policy" {
  name   = "${var.cluster_name}-app-irsa-policy"
  policy = data.aws_iam_policy_document.app_policy.json
}

resource "aws_iam_role_policy_attachment" "app_policy_attach" {
  role       = aws_iam_role.app_irsa_role.name
  policy_arn = aws_iam_policy.app_policy.arn
}

# -----------------------------------------------------------------------------
# Kubernetes provider + SA annotation for app IRSA binding
# NOTE: since endpoint is private-only, run Terraform from inside VPC/network path.
# -----------------------------------------------------------------------------
data "aws_eks_cluster" "this" {
  name = aws_eks_cluster.this.name
}

data "aws_eks_cluster_auth" "this" {
  name = aws_eks_cluster.this.name
}

provider "kubernetes" {
  host                   = data.aws_eks_cluster.this.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
  token                  = data.aws_eks_cluster_auth.this.token
}

resource "kubernetes_namespace" "app" {
  metadata {
    name = var.app_namespace
  }
}

resource "kubernetes_service_account" "app" {
  metadata {
    name      = var.app_service_account_name
    namespace = kubernetes_namespace.app.metadata[0].name
    annotations = {
      "eks.amazonaws.com/role-arn" = aws_iam_role.app_irsa_role.arn
    }
  }
}

# -----------------------------------------------------------------------------
# EKS Add-ons with explicit version pinning
# -----------------------------------------------------------------------------
resource "aws_eks_addon" "vpc_cni" {
  cluster_name             = aws_eks_cluster.this.name
  addon_name               = "vpc-cni"
  addon_version            = var.addon_versions["vpc-cni"]
  service_account_role_arn = aws_iam_role.cni_irsa_role.arn

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.managed]
}

resource "aws_eks_addon" "coredns" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "coredns"
  addon_version = var.addon_versions["coredns"]

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.managed]
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "kube-proxy"
  addon_version = var.addon_versions["kube-proxy"]

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "OVERWRITE"

  depends_on = [aws_eks_node_group.managed]
}
```

---

### `variables.tf`

```hcl
variable "region" {
  type        = string
  description = "AWS region"
}

variable "cluster_name" {
  type        = string
  description = "EKS cluster name"
}

variable "kubernetes_version" {
  type        = string
  description = "EKS Kubernetes version"
  default     = "1.30"
}

variable "private_subnet_ids" {
  type        = list(string)
  description = "Private subnet IDs for cluster and node group"
}

variable "cluster_log_retention_days" {
  type        = number
  default     = 30
}

variable "node_instance_types" {
  type        = list(string)
  default     = ["m6i.large"]
}

variable "node_min_size" {
  type    = number
  default = 2
}

variable "node_desired_size" {
  type    = number
  default = 3
}

variable "node_max_size" {
  type    = number
  default = 6
}

variable "node_ami_id" {
  type        = string
  description = "AMI ID for worker nodes (pin explicitly for deterministic builds)"
}

variable "app_namespace" {
  type    = string
  default = "payments"
}

variable "app_service_account_name" {
  type    = string
  default = "payments-api"
}

variable "app_s3_bucket_arn" {
  type        = string
  description = "ARN of app bucket for IRSA example"
}

variable "addon_versions" {
  type = map(string)
  # Example versions; update to match your cluster version/region:
  # aws eks describe-addon-versions --addon-name coredns --kubernetes-version 1.30
  default = {
    "vpc-cni"   = "v1.19.0-eksbuild.1"
    "coredns"   = "v1.11.3-eksbuild.1"
    "kube-proxy" = "v1.30.0-eksbuild.2"
  }
}
```

---

### `outputs.tf`

```hcl
output "cluster_name" {
  value = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  value = aws_eks_cluster.this.endpoint
}

output "cluster_oidc_issuer" {
  value = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

output "app_irsa_role_arn" {
  value = aws_iam_role.app_irsa_role.arn
}
```

---

If you want, I can also generate a **production-ready split layout** (`network/`, `eks/`, `irsa/` modules), plus a **tfvars example** and a **security checklist** (Config, GuardDuty, Security Hub, restricted SG/NACL, etc.).