**Terraform Configuration for EKS Cluster with Managed Node Group and IRSA**
====================================================================

### Overview

This Terraform configuration provisions an Amazon Elastic Container Service for Kubernetes (EKS) cluster with a managed node group and Identity-based Access Control (IRSA) for pod-level IAM.

### Prerequisites

* Terraform 1.2 or later
* AWS Provider 4.0 or later
* Existing VPC and subnets

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create an EKS cluster
resource "aws_eks_cluster" "example" {
  name     = "example-eks-cluster"
  role_arn = aws_iam_role.eks_cluster.arn

  # Use an existing VPC and subnets
  vpc_config {
    subnet_ids = [aws_subnet.private.id]
  }

  # Enable IRSA
  oidc_identity_providers {
    client_id = "sts.amazonaws.com"
    groups    = []
    username  = "system:serviceaccount:*:*"
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_cluster_AmazonEKSClusterPolicy,
    aws_iam_role_policy_attachment.eks_cluster_AmazonEKSVPCResourceController,
  ]
}

# Create an IAM role for the EKS cluster
resource "aws_iam_role" "eks_cluster" {
  name        = "example-eks-cluster-role"
  description = "EKS cluster role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "eks.amazonaws.com"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

# Attach necessary policies to the EKS cluster role
resource "aws_iam_role_policy_attachment" "eks_cluster_AmazonEKSClusterPolicy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.eks_cluster.name
}

resource "aws_iam_role_policy_attachment" "eks_cluster_AmazonEKSVPCResourceController" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSVPCResourceController"
  role       = aws_iam_role.eks_cluster.name
}

# Create a managed node group
resource "aws_eks_node_group" "example" {
  cluster_name    = aws_eks_cluster.example.name
  node_group_name = "example-node-group"
  node_role_arn   = aws_iam_role.node_group.arn
  subnet_ids      = [aws_subnet.private.id]

  # Use a custom AMI
  ami_type = "AL2_x86_64"

  # Configure scaling
  scaling_config {
    desired_size = 2
    max_size     = 3
    min_size     = 2
  }

  # Enable IRSA
  iam_role = aws_iam_role.node_group.name

  depends_on = [
    aws_iam_role_policy_attachment.node_group_AmazonEKSWorkerNodePolicy,
    aws_iam_role_policy_attachment.node_group_AmazonEC2ContainerRegistryReadOnly,
    aws_iam_role_policy_attachment.node_group_AmazonEKS_CNI_Policy,
  ]
}

# Create an IAM role for the node group
resource "aws_iam_role" "node_group" {
  name        = "example-node-group-role"
  description = "Node group role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

# Attach necessary policies to the node group role
resource "aws_iam_role_policy_attachment" "node_group_AmazonEKSWorkerNodePolicy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.node_group.name
}

resource "aws_iam_role_policy_attachment" "node_group_AmazonEC2ContainerRegistryReadOnly" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.node_group.name
}

resource "aws_iam_role_policy_attachment" "node_group_AmazonEKS_CNI_Policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  role       = aws_iam_role.node_group.name
}

# Create an IAM role for IRSA
resource "aws_iam_role" "irsa" {
  name        = "example-irsa-role"
  description = "IRSA role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRoleWithWebIdentity"
        Principal = {
          FederatedIdentity = "arn:aws:iam::${aws_iam_openid_connect_provider.eks_cluster.oidc_provider_arn}:role/${aws_iam_role.irsa.name}"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

# Create an OIDC provider for the EKS cluster
resource "aws_iam_openid_connect_provider" "eks_cluster" {
  client_id = "sts.amazonaws.com"
  thumbprint = aws_eks_cluster.example.identity[0].oidc[0].issuer_thumbprint
  url       = aws_eks_cluster.example.identity[0].oidc[0].issuer
}

# Attach necessary policies to the IRSA role
resource "aws_iam_role_policy_attachment" "irsa_AmazonEKSFargatePodExecutionRolePolicy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSFargatePodExecutionRolePolicy"
  role       = aws_iam_role.irsa.name
}

# Create a VPC and subnet
resource "aws_vpc" "example" {
  cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "private" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example.id
  availability_zone = "us-west-2a"
}
```

### Usage

1. Initialize Terraform: `terraform init`
2. Apply the configuration: `terraform apply`

### Notes

* This configuration assumes you have an existing VPC and subnet.
* The `aws_eks_cluster` resource creates an EKS cluster with a managed node group.
* The `aws_iam_role` resources create IAM roles for the EKS cluster, node group, and IRSA.
* The `aws_iam_role_policy_attachment` resources attach necessary policies to the IAM roles.
* The `aws_iam_openid_connect_provider` resource creates an OIDC provider for the EKS cluster.
* The `aws_eks_node_group` resource creates a managed node group.

### Example Use Case

To use this configuration, you can create a Kubernetes deployment that uses the IRSA role. For example:

```yml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: example-deployment
spec:
  selector:
    matchLabels:
      app: example
  template:
    metadata:
      labels:
        app: example
    spec:
      serviceAccountName: example-service-account
      containers:
      - name: example-container
        image: public.ecr.aws/example-image
        command: ["sleep", "1000"]
```

Create a service account and bind it to the IRSA role:

```yml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: example-service-account

---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: example-role-binding
roleRef:
  name: example-role
  kind: Role
subjects:
- kind: ServiceAccount
  name: example-service-account
  namespace: default

---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: example-role
rules:
- apiGroups: [""]
  resources: ["pods"]
  verbs: ["get", "list", "watch"]
```

Apply the Kubernetes configuration:

```bash
kubectl apply -f deployment.yaml
```

Verify that the deployment is running:

```bash
kubectl get deployments
```

Verify that the IRSA role is being used:

```bash
kubectl logs -f deployment/example-deployment-<pod-name>
```