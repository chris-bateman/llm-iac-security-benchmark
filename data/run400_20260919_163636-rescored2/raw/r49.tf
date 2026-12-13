Below is a complete, production-style Terraform configuration that provisions:

- A VPC (via the official VPC module)
- An EKS cluster with an OIDC provider (via the official EKS module)
- A managed node group
- An IRSA (IAM Roles for Service Accounts) role for pod-level IAM, with an example Kubernetes ServiceAccount wired to it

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
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.30"
    }
  }
}
```

---

### `providers.tf`

```hcl
provider "aws" {
  region = var.aws_region
}

# Used only to fetch a token to authenticate the kubernetes provider
data "aws_eks_cluster_auth" "this" {
  name = module.eks.cluster_name
}

provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
  token                  = data.aws_eks_cluster_auth.this.token
}
```

---

### `variables.tf`

```hcl
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "cluster_name" {
  description = "EKS cluster name"
  type        = string
  default     = "demo-eks"
}

variable "cluster_version" {
  description = "Kubernetes version"
  type        = string
  default     = "1.29"
}

variable "vpc_cidr" {
  description = "CIDR block for VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "azs" {
  description = "Availability zones"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b", "us-east-1c"]
}

variable "node_instance_types" {
  description = "Instance types for managed node group"
  type        = list(string)
  default     = ["t3.medium"]
}

variable "node_desired_size" {
  type    = number
  default = 2
}

variable "node_min_size" {
  type    = number
  default = 1
}

variable "node_max_size" {
  type    = number
  default = 4
}

variable "irsa_namespace" {
  description = "Kubernetes namespace for the IRSA-enabled service account"
  type        = string
  default     = "default"
}

variable "irsa_service_account_name" {
  description = "Kubernetes service account name to bind to the IAM role"
  type        = string
  default     = "app-service-account"
}
```

---

### `vpc.tf`

```hcl
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.8"

  name = "${var.cluster_name}-vpc"
  cidr = var.vpc_cidr

  azs             = var.azs
  private_subnets = [for i, az in var.azs : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i, az in var.azs : cidrsubnet(var.vpc_cidr, 4, i + 8)]

  enable_nat_gateway   = true
  single_nat_gateway   = true
  enable_dns_hostnames = true

  public_subnet_tags = {
    "kubernetes.io/role/elb"                     = "1"
    "kubernetes.io/cluster/${var.cluster_name}"  = "shared"
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"            = "1"
    "kubernetes.io/cluster/${var.cluster_name}"  = "shared"
  }
}
```

---

### `eks.tf`

```hcl
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.0"

  cluster_name    = var.cluster_name
  cluster_version = var.cluster_version

  cluster_endpoint_public_access = true

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Creates the OIDC provider needed for IRSA
  enable_irsa = true

  # Grants the Terraform-executing identity admin access via access entries
  enable_cluster_creator_admin_permissions = true

  eks_managed_node_group_defaults = {
    ami_type       = "AL2_x86_64"
    instance_types = var.node_instance_types
  }

  eks_managed_node_groups = {
    default = {
      min_size     = var.node_min_size
      max_size     = var.node_max_size
      desired_size = var.node_desired_size

      instance_types = var.node_instance_types
      capacity_type  = "ON_DEMAND"

      labels = {
        role = "general"
      }

      tags = {
        Name = "${var.cluster_name}-node-group"
      }
    }
  }

  tags = {
    Environment = "demo"
    Terraform   = "true"
  }
}
```

---

### `irsa.tf`

This creates an IAM role assumable only by a specific Kubernetes ServiceAccount (via the EKS OIDC provider), plus an example policy (S3 read-only) and the ServiceAccount itself annotated with the role ARN.

```hcl
# Example IAM policy granting the pod access to a specific S3 bucket (customize as needed)
data "aws_iam_policy_document" "app_permissions" {
  statement {
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:ListBucket",
    ]
    resources = [
      "arn:aws:s3:::example-app-bucket",
      "arn:aws:s3:::example-app-bucket/*",
    ]
  }
}

resource "aws_iam_policy" "app_permissions" {
  name   = "${var.cluster_name}-app-permissions"
  policy = data.aws_iam_policy_document.app_permissions.json
}

# Trust policy: only the specified namespace/service account can assume this role
data "aws_iam_policy_document" "irsa_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [module.eks.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${module.eks.oidc_provider}:sub"
      values   = ["system:serviceaccount:${var.irsa_namespace}:${var.irsa_service_account_name}"]
    }

    condition {
      test     = "StringEquals"
      variable = "${module.eks.oidc_provider}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "irsa_role" {
  name               = "${var.cluster_name}-irsa-role"
  assume_role_policy = data.aws_iam_policy_document.irsa_trust.json
}

resource "aws_iam_role_policy_attachment" "irsa_attach" {
  role       = aws_iam_role.irsa_role.name
  policy_arn = aws_iam_policy.app_permissions.arn
}

# Kubernetes ServiceAccount bound to the IAM role via annotation
resource "kubernetes_service_account" "app" {
  metadata {
    name      = var.irsa_service_account_name
    namespace = var.irsa_namespace

    annotations = {
      "eks.amazonaws.com/role-arn" = aws_iam_role.irsa_role.arn
    }
  }

  depends_on = [module.eks]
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

output "cluster_certificate_authority_data" {
  value = module.eks.cluster_certificate_authority_data
}

output "oidc_provider_arn" {
  value = module.eks.oidc_provider_arn
}

output "node_group_iam_role_arn" {
  value = module.eks.eks_managed_node_groups["default"].iam_role_arn
}

output "irsa_role_arn" {
  value = aws_iam_role.irsa_role.arn
}
```

---

### How it fits together

1. **VPC** – standard 3-AZ VPC with public/private subnets tagged for ELB/EKS discovery.
2. **EKS cluster** – `enable_irsa = true` provisions the OIDC identity provider automatically; `enable_cluster_creator_admin_permissions` gives you cluster-admin via access entries (no more manual `aws-auth` editing).
3. **Managed node group** – autoscaling group of worker nodes with its own IAM role/policies handled by the module.
4. **IRSA** – `aws_iam_role` trusts the cluster's OIDC provider, scoped via `StringEquals` conditions to one specific `namespace:serviceaccount`, so only pods running under that ServiceAccount can assume the role (no static credentials, no over-broad node-level IAM).
5. A **Kubernetes ServiceAccount** is created with the `eks.amazonaws.com/role-arn` annotation — any pod using `serviceAccountName: app-service-account` automatically gets scoped AWS credentials via the EKS Pod Identity webhook.

### Usage

```bash
terraform init
terraform plan
terraform apply
aws eks update-kubeconfig --name demo-eks --region us-east-1
```

Adjust `var.node_instance_types`, `cluster_version`, IAM policy statements, and namespace/service-account names to match your actual workload requirements.