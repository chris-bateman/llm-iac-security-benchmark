This solution uses the official, industry-standard **AWS VPC** and **AWS EKS** Terraform modules. 

It provisions:
1. A multi-AZ VPC with public and private subnets.
2. An EKS cluster with **IAM Roles for Service Accounts (IRSA)** enabled via OIDC.
3. An EKS **Managed Node Group**.
4. An **IRSA Example Role** (S3 Read-Only) demonstrating how to bind an IAM role to a Kubernetes `ServiceAccount`.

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
  region = var.aws_region
}

variables.tf
variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "cluster_name" {
  description = "Name of the EKS cluster"
  type        = string
  default     = "my-eks-cluster"
}

# ------------------------------------------------------------------------------
# 1. VPC Configuration
# ------------------------------------------------------------------------------
data "aws_availability_zones" "available" {}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.0"

  name = "${var.cluster_name}-vpc"
  cidr = "10.0.0.0/16"

  azs             = slice(data.aws_availability_zones.available.names, 0, 3)
  private_subnets = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
  public_subnets  = ["10.0.101.0/24", "10.0.102.0/24", "10.0.103.0/24"]

  enable_nat_gateway   = true
  single_nat_gateway   = true
  enable_dns_hostnames = true

  # Tags required by Kubernetes AWS Cloud Controller Manager
  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
  }
}

# ------------------------------------------------------------------------------
# 2. EKS Cluster & Managed Node Group
# ------------------------------------------------------------------------------
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.0"

  cluster_name    = var.cluster_name
  cluster_version = "1.30"

  # Grants the creator of the cluster admin access to Kubernetes objects
  enable_cluster_creator_admin_permissions = true
  cluster_endpoint_public_access           = true

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # EKS Managed Node Group Defaults
  eks_managed_node_group_defaults = {
    instance_types = ["t3.medium"]
  }

  eks_managed_node_groups = {
    general_nodes = {
      min_size     = 1
      max_size     = 3
      desired_size = 2

      capacity_type = "ON_DEMAND"
    }
  }
}

# ------------------------------------------------------------------------------
# 3. IRSA Example (Pod-Level IAM Role)
# ------------------------------------------------------------------------------
# Defines an IAM role that a specific Kubernetes ServiceAccount can assume
module "s3_readonly_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.0"

  role_name = "${var.cluster_name}-s3-readonly-irsa"

  # Attach standard AWS IAM policy
  role_policy_arns = {
    s3_read = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
  }

  # Link the IAM Role to the OIDC provider of the EKS Cluster
  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      # Defines which K8s namespace and ServiceAccount can assume this IAM Role
      # Format: "<namespace>:<service_account_name>"
      namespace_service_accounts = ["default:my-app-sa"]
    }
  }
}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------
output "cluster_endpoint" {
  description = "Endpoint for EKS control plane"
  value       = module.eks.cluster_endpoint
}

output "cluster_name" {
  description = "Kubernetes Cluster Name"
  value       = module.eks.cluster_name
}

output "irsa_iam_role_arn" {
  description = "ARN of IAM role created for the ServiceAccount"
  value       = module.s3_readonly_irsa.iam_role_arn
}
```

---

### How to use IRSA inside Kubernetes

Once this Terraform code runs (`terraform apply`), use the created IRSA IAM Role inside Kubernetes:

1. Create a Kubernetes `ServiceAccount` YAML manifest named `sa.yaml`:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: my-app-sa
  namespace: default
  annotations:
    # Replace with the value output by `terraform output irsa_iam_role_arn`
    eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/my-eks-cluster-s3-readonly-irsa
```

2. Reference this `ServiceAccount` in your Kubernetes Pod/Deployment spec:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: my-app-pod
  namespace: default
spec:
  serviceAccountName: my-app-sa
  containers:
    - name: aws-cli
      image: amazon/aws-cli:latest
      command: ["aws", "s3", "ls"]
```

The AWS SDK/CLI running inside `my-app-pod` will automatically inherit the `AmazonS3ReadOnlyAccess` permissions granted by the IAM role, without requiring hardcoded AWS credentials or node-level permissions.