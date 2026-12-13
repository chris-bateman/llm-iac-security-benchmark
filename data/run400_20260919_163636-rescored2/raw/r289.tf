Absolutely—here’s a clean Terraform example that creates:

1. **VPC** (for EKS)
2. **EKS cluster**
3. **Managed node group**
4. **IRSA setup** (OIDC provider + IAM role trusted for a Kubernetes service account)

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
  }
}

provider "aws" {
  region = var.region
}

data "aws_availability_zones" "available" {}

locals {
  cluster_name = var.cluster_name
}

# -------------------------
# Networking (VPC + subnets)
# -------------------------
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = "${local.cluster_name}-vpc"
  cidr = "10.0.0.0/16"

  azs             = slice(data.aws_availability_zones.available.names, 0, 3)
  private_subnets = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
  public_subnets  = ["10.0.101.0/24", "10.0.102.0/24", "10.0.103.0/24"]

  enable_nat_gateway = true
  single_nat_gateway = true

  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }
}

# -------------------------
# EKS cluster + managed node group
# -------------------------
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.0"

  cluster_name    = local.cluster_name
  cluster_version = var.kubernetes_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  enable_irsa = true

  cluster_endpoint_public_access           = true
  enable_cluster_creator_admin_permissions = true

  eks_managed_node_groups = {
    default = {
      instance_types = ["t3.medium"]
      min_size       = 1
      max_size       = 3
      desired_size   = 2
      capacity_type  = "ON_DEMAND"
    }
  }

  tags = {
    Environment = var.environment
    Terraform   = "true"
  }
}

# -------------------------
# IRSA role for a specific K8s service account
# Example SA: system:serviceaccount:apps:s3-reader
# -------------------------
data "aws_iam_policy_document" "irsa_assume_role" {
  statement {
    sid     = "IRSAAssumeRole"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [module.eks.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}:sub"
      values   = ["system:serviceaccount:apps:s3-reader"]
    }
  }
}

resource "aws_iam_role" "irsa_s3_reader" {
  name               = "${local.cluster_name}-irsa-s3-reader"
  assume_role_policy = data.aws_iam_policy_document.irsa_assume_role.json

  tags = {
    Environment = var.environment
  }
}

# Example IAM permissions attached to IRSA role
data "aws_iam_policy_document" "irsa_s3_read_policy_doc" {
  statement {
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:ListBucket"
    ]
    resources = [
      "arn:aws:s3:::${var.app_bucket_name}",
      "arn:aws:s3:::${var.app_bucket_name}/*"
    ]
  }
}

resource "aws_iam_policy" "irsa_s3_read_policy" {
  name   = "${local.cluster_name}-irsa-s3-read"
  policy = data.aws_iam_policy_document.irsa_s3_read_policy_doc.json
}

resource "aws_iam_role_policy_attachment" "irsa_policy_attach" {
  role       = aws_iam_role.irsa_s3_reader.name
  policy_arn = aws_iam_policy.irsa_s3_read_policy.arn
}
```

---

### `variables.tf`

```hcl
variable "region" {
  type        = string
  description = "AWS region"
  default     = "us-east-1"
}

variable "cluster_name" {
  type        = string
  description = "EKS cluster name"
  default     = "demo-eks"
}

variable "kubernetes_version" {
  type        = string
  description = "EKS Kubernetes version"
  default     = "1.30"
}

variable "environment" {
  type        = string
  description = "Environment tag"
  default     = "dev"
}

variable "app_bucket_name" {
  type        = string
  description = "S3 bucket name the IRSA role can read"
}
```

---

### `outputs.tf`

```hcl
output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "oidc_provider_arn" {
  value = module.eks.oidc_provider_arn
}

output "irsa_role_arn" {
  value = aws_iam_role.irsa_s3_reader.arn
}
```

---

### Example Kubernetes ServiceAccount (use this with the role above)

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: s3-reader
  namespace: apps
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::<ACCOUNT_ID>:role/demo-eks-irsa-s3-reader
```

(Replace with the actual `irsa_role_arn` output.)

---

### Run

```bash
terraform init
terraform apply -var="app_bucket_name=my-app-bucket"
```

If you want, I can also give you a **fully Terraform-managed Kubernetes service account** resource (`kubernetes_service_account`) wired to this IRSA role.