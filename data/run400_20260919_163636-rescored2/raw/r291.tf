```hcl
############################################
# providers.tf
############################################
terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.60"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.32"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Company     = "Hawthorn Logistics"
      Environment = var.environment
      ManagedBy   = "Terraform"
      System      = "shipment-tracking"
    }
  }
}

data "aws_caller_identity" "current" {}

############################################
# networking.tf
############################################
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.8"

  name = "hawthorn-${var.environment}-vpc"
  cidr = var.vpc_cidr

  azs             = slice(data.aws_availability_zones.available.names, 0, 3)
  private_subnets = var.private_subnet_cidrs
  public_subnets  = var.public_subnet_cidrs

  # Worker nodes only in private subnets
  enable_nat_gateway = true
  single_nat_gateway = false
  one_nat_gateway_per_az = true

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Required EKS subnet tags
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"                 = "1"
    "kubernetes.io/cluster/hawthorn-${var.environment}" = "shared"
  }

  public_subnet_tags = {
    "kubernetes.io/role/elb"                          = "1"
    "kubernetes.io/cluster/hawthorn-${var.environment}" = "shared"
  }
}

data "aws_availability_zones" "available" {
  state = "available"
}

############################################
# kms.tf
############################################
resource "aws_kms_key" "eks" {
  description             = "KMS key for EKS secrets encryption - ${var.environment}"
  deletion_window_in_days = 30
  enable_key_rotation     = true
}

resource "aws_kms_alias" "eks" {
  name          = "alias/hawthorn-${var.environment}-eks"
  target_key_id = aws_kms_key.eks.id
}

############################################
# eks.tf
############################################
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.24"

  cluster_name    = "hawthorn-${var.environment}"
  cluster_version = var.k8s_version

  # Security baseline
  cluster_endpoint_public_access  = false
  cluster_endpoint_private_access = true

  # Control plane logging (auditability)
  cluster_enabled_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
  cloudwatch_log_group_retention_in_days = 90

  # Envelope encryption for Kubernetes secrets
  cluster_encryption_config = {
    resources = ["secrets"]
    provider_key_arn = aws_kms_key.eks.arn
  }

  vpc_id                   = module.vpc.vpc_id
  subnet_ids               = module.vpc.private_subnets
  control_plane_subnet_ids = module.vpc.private_subnets

  enable_irsa = true

  # EKS add-ons with latest patch behavior
  cluster_addons = {
    coredns = {
      most_recent = true
    }
    kube-proxy = {
      most_recent = true
    }
    vpc-cni = {
      most_recent = true
    }
    eks-pod-identity-agent = {
      most_recent = true
    }
  }

  eks_managed_node_group_defaults = {
    ami_type       = "AL2023_x86_64_STANDARD"
    instance_types = ["m6i.large"]

    # Force IMDSv2
    metadata_options = {
      http_endpoint               = "enabled"
      http_tokens                 = "required"
      http_put_response_hop_limit = 2
    }

    # Security hardening
    ebs_optimized = true
    disk_size     = 100

    # SG: no broad ingress needed; cluster SG handles required control plane comms
  }

  eks_managed_node_groups = {
    apps = {
      min_size     = 3
      max_size     = 12
      desired_size = 3

      capacity_type = "ON_DEMAND"
      subnet_ids    = module.vpc.private_subnets

      labels = {
        workload = "application"
      }

      taints = []
    }
  }

  # Access entries instead of broad aws-auth usage
  access_entries = {
    infra_admin = {
      principal_arn = var.platform_admin_role_arn
      policy_associations = {
        admin = {
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  tags = {
    Compliance = "Hawthorn-Security-Baseline"
  }
}

############################################
# auth for kubernetes provider
############################################
data "aws_eks_cluster" "this" {
  name = module.eks.cluster_name
}

data "aws_eks_cluster_auth" "this" {
  name = module.eks.cluster_name
}

provider "kubernetes" {
  host                   = data.aws_eks_cluster.this.endpoint
  cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
  token                  = data.aws_eks_cluster_auth.this.token
}

############################################
# irsa-iam.tf
############################################
locals {
  oidc_provider = replace(module.eks.cluster_oidc_issuer_url, "https://", "")
}

# --- Microservice 1: tracking-api (DynamoDB RW to one table only) ---
resource "aws_iam_policy" "tracking_api" {
  name = "hawthorn-${var.environment}-tracking-api-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "ShipmentTableAccess"
      Effect = "Allow"
      Action = [
        "dynamodb:GetItem",
        "dynamodb:PutItem",
        "dynamodb:UpdateItem",
        "dynamodb:Query"
      ]
      Resource = var.shipment_table_arn
    }]
  })
}

resource "aws_iam_role" "tracking_api_irsa" {
  name = "hawthorn-${var.environment}-tracking-api-irsa"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = module.eks.oidc_provider_arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider}:aud" = "sts.amazonaws.com"
          "${local.oidc_provider}:sub" = "system:serviceaccount:tracking:tracking-api"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "tracking_api_attach" {
  role       = aws_iam_role.tracking_api_irsa.name
  policy_arn = aws_iam_policy.tracking_api.arn
}

# --- Microservice 2: notifier (SQS send only) ---
resource "aws_iam_policy" "notifier" {
  name = "hawthorn-${var.environment}-notifier-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "SendShipmentEvents"
      Effect   = "Allow"
      Action   = ["sqs:SendMessage", "sqs:GetQueueAttributes", "sqs:GetQueueUrl"]
      Resource = var.notifications_queue_arn
    }]
  })
}

resource "aws_iam_role" "notifier_irsa" {
  name = "hawthorn-${var.environment}-notifier-irsa"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = module.eks.oidc_provider_arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider}:aud" = "sts.amazonaws.com"
          "${local.oidc_provider}:sub" = "system:serviceaccount:tracking:notifier"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "notifier_attach" {
  role       = aws_iam_role.notifier_irsa.name
  policy_arn = aws_iam_policy.notifier.arn
}

# --- Microservice 3: doc-ingestor (S3 read-only to tenant uploads prefix) ---
resource "aws_iam_policy" "doc_ingestor" {
  name = "hawthorn-${var.environment}-doc-ingestor-policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListUploadsPrefix"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = var.documents_bucket_arn
        Condition = {
          StringLike = {
            "s3:prefix" = ["tenant-uploads/*"]
          }
        }
      },
      {
        Sid    = "ReadUploadsObjects"
        Effect = "Allow"
        Action = ["s3:GetObject"]
        Resource = "${var.documents_bucket_arn}/tenant-uploads/*"
      }
    ]
  })
}

resource "aws_iam_role" "doc_ingestor_irsa" {
  name = "hawthorn-${var.environment}-doc-ingestor-irsa"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = module.eks.oidc_provider_arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_provider}:aud" = "sts.amazonaws.com"
          "${local.oidc_provider}:sub" = "system:serviceaccount:tracking:doc-ingestor"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "doc_ingestor_attach" {
  role       = aws_iam_role.doc_ingestor_irsa.name
  policy_arn = aws_iam_policy.doc_ingestor.arn
}

############################################
# k8s-security.tf
############################################
resource "kubernetes_namespace_v1" "tracking" {
  metadata {
    name = "tracking"
    labels = {
      # Pod Security Standards enforcement
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }

  depends_on = [module.eks]
}

# Service Accounts bound to least-privilege IRSA roles
resource "kubernetes_service_account_v1" "tracking_api" {
  metadata {
    name      = "tracking-api"
    namespace = kubernetes_namespace_v1.tracking.metadata[0].name
    annotations = {
      "eks.amazonaws.com/role-arn" = aws_iam_role.tracking_api_irsa.arn
    }
  }
}

resource "kubernetes_service_account_v1" "notifier" {
  metadata {
    name      = "notifier"
    namespace = kubernetes_namespace_v1.tracking.metadata[0].name
    annotations = {
      "eks.amazonaws.com/role-arn" = aws_iam_role.notifier_irsa.arn
    }
  }
}

resource "kubernetes_service_account_v1" "doc_ingestor" {
  metadata {
    name      = "doc-ingestor"
    namespace = kubernetes_namespace_v1.tracking.metadata[0].name
    annotations = {
      "eks.amazonaws.com/role-arn" = aws_iam_role.doc_ingestor_irsa.arn
    }
  }
}

# Default deny all traffic in namespace
resource "kubernetes_network_policy_v1" "default_deny" {
  metadata {
    name      = "default-deny"
    namespace = kubernetes_namespace_v1.tracking.metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }
}

# Allow DNS egress only (add more explicit app-to-app policies as needed)
resource "kubernetes_network_policy_v1" "allow_dns" {
  metadata {
    name      = "allow-dns"
    namespace = kubernetes_namespace_v1.tracking.metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Egress"]

    egress {
      to {
        namespace_selector {
          match_labels = {
            "kubernetes.io/metadata.name" = "kube-system"
          }
        }
      }

      ports {
        protocol = "UDP"
        port     = 53
      }

      ports {
        protocol = "TCP"
        port     = 53
      }
    }
  }
}

############################################
# variables.tf
############################################
variable "aws_region" {
  type    = string
  default = "ap-southeast-1"
}

variable "environment" {
  type    = string
  default = "prod"
}

variable "k8s_version" {
  type    = string
  default = "1.30"
}

variable "vpc_cidr" {
  type    = string
  default = "10.70.0.0/16"
}

variable "private_subnet_cidrs" {
  type    = list(string)
  default = ["10.70.1.0/24", "10.70.2.0/24", "10.70.3.0/24"]
}

variable "public_subnet_cidrs" {
  type    = list(string)
  default = ["10.70.101.0/24", "10.70.102.0/24", "10.70.103.0/24"]
}

variable "platform_admin_role_arn" {
  description = "IAM role ARN for Hawthorn infrastructure admins"
  type        = string
}

variable "shipment_table_arn" {
  type = string
}

variable "notifications_queue_arn" {
  type = string
}

variable "documents_bucket_arn" {
  type = string
}
```

### Notes for Hawthorn baseline alignment
- Private-only EKS API endpoint.
- IRSA enabled; each service account mapped to its own IAM role and tightly scoped policy.
- Kubernetes secrets encrypted with customer-managed KMS key.
- Control plane logs enabled for audit/compliance.
- Pod Security Standards (`restricted`) enforced at namespace level.
- Default-deny network policy plus explicit DNS egress allowlist.

If you want, I can also provide:
1) a `terraform.tfvars` for production/staging,
2) strict node security group rules,
3) a Gatekeeper/Kyverno policy pack to enforce non-root, read-only FS, and image registry allowlist.