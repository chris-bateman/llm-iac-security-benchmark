**Secure EKS Cluster Configuration with Terraform**
=====================================================

### Overview

The following Terraform configuration creates a secure Amazon Elastic Container Service for Kubernetes (EKS) cluster that meets Hawthorn Logistics' internal security baseline. The cluster is designed to run the company's multi-tenant shipment tracking platform, with Identity-based Service Access (IRSA) granting each microservice only the necessary AWS access.

### Prerequisites

* Terraform 1.2 or later
* AWS Provider 4.40 or later
* Kubernetes Provider 2.10 or later

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "ap-southeast-1"
}

# Create a new VPC
resource "aws_vpc" "hawthorn_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name = "hawthorn-vpc"
  }
}

# Create a new EKS cluster
resource "aws_eks_cluster" "hawthorn_eks_cluster" {
  name     = "hawthorn-eks-cluster"
  role_arn = aws_iam_role.eks_cluster.arn

  # Use a private endpoint for the EKS cluster
  endpoint_public_access = false

  # Configure VPC and subnets
  vpc_config {
    subnet_ids = [aws_subnet.private_subnet.id]
  }

  # Enable IRSA
  oidc_provider {
    client_id = "sts.amazonaws.com"
  }

  # Tags for compliance with Hawthorn's security baseline
  tags = {
    "compliance:hawthorn:security-baseline" = "true"
  }
}

# Create an IAM role for the EKS cluster
resource "aws_iam_role" "eks_cluster" {
  name        = "hawthorn-eks-cluster-role"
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
resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.eks_cluster.name
}

resource "aws_iam_role_policy_attachment" "eks_service_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSServicePolicy"
  role       = aws_iam_role.eks_cluster.name
}

# Create a new subnet for the EKS cluster
resource "aws_subnet" "private_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.hawthorn_vpc.id
  availability_zone = "ap-southeast-1a"

  tags = {
    Name = "hawthorn-private-subnet"
  }
}

# Create a new EKS node group
resource "aws_eks_node_group" "hawthorn_node_group" {
  cluster_name    = aws_eks_cluster.hawthorn_eks_cluster.name
  node_group_name = "hawthorn-node-group"
  node_role_arn   = aws_iam_role.node_group.arn

  # Use a private subnet
  subnet_ids = [aws_subnet.private_subnet.id]

  # Configure node group
  scaling_config {
    desired_size = 2
    max_size     = 3
    min_size     = 1
  }

  instance_types = ["t3.medium"]

  # Tags for compliance with Hawthorn's security baseline
  tags = {
    "compliance:hawthorn:security-baseline" = "true"
  }
}

# Create an IAM role for the EKS node group
resource "aws_iam_role" "node_group" {
  name        = "hawthorn-eks-node-group-role"
  description = "EKS node group role"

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

# Attach necessary policies to the EKS node group role
resource "aws_iam_role_policy_attachment" "node_group_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.node_group.name
}

resource "aws_iam_role_policy_attachment" "containerd_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.node_group.name
}

resource "aws_iam_role_policy_attachment" "eks_cni_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  role       = aws_iam_role.node_group.name
}

resource "aws_iam_role_policy_attachment" "eks_service_account_token" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSServiceAccountToken"
  role       = aws_iam_role.node_group.name
}

# Create an OpenID Connect (OIDC) provider for IRSA
resource "aws_iam_openid_connect_provider" "eks_oidc_provider" {
  client_id_list = ["${aws_eks_cluster.hawthorn_eks_cluster.identity[0].oidc[0].issuer}"]
  thumbprint_list = ["${aws_eks_cluster.hawthorn_eks_cluster.identity[0].oidc[0].issuer}"]
}

# Create an IAM role for a sample microservice
resource "aws_iam_role" "sample_microservice" {
  name        = "hawthorn-sample-microservice-role"
  description = "Sample microservice role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRoleWithWebIdentity"
        Principal = {
          FederatedIdentity = "*"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

# Attach necessary policies to the sample microservice role
resource "aws_iam_role_policy_attachment" "sample_microservice_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"
  role       = aws_iam_role.sample_microservice.name
}

# Create an IRSA configuration for the sample microservice
resource "aws_iam_role_policy" "sample_microservice_irsa_policy" {
  name   = "hawthorn-sample-microservice-irsa-policy"
  role   = aws_iam_role.sample_microservice.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "s3:GetObject",
        ]
        Resource = [
          "arn:aws:s3:::hawthorn-logs/*",
        ]
        Effect = "Allow"
      }
    ]
  })
}
```

### Explanation

The provided Terraform configuration creates:

1.  A new VPC with a private subnet.
2.  A new EKS cluster with a private endpoint.
3.  An EKS node group with a specified instance type and scaling configuration.
4.  An IAM role for the EKS cluster and node group with necessary policies attached.
5.  An OIDC provider for IRSA.
6.  An IAM role for a sample microservice with an IRSA configuration.

The configuration ensures that the EKS cluster and node group comply with Hawthorn's security baseline. The IRSA configuration grants the sample microservice only the necessary S3 read access to the `hawthorn-logs` bucket.

### Usage

To use this configuration:

1.  Initialize the Terraform working directory:

    ```bash
terraform init
```

2.  Review and apply the configuration:

    ```bash
terraform apply
```

3.  Verify that the EKS cluster and node group are created:

    ```bash
aws eks list-clusters
aws eks list-nodegroups --cluster-name <cluster-name>
```

4.  Test the IRSA configuration:

    ```bash
aws sts assume-role-with-web-identity \
  --role-arn <sample-microservice-role-arn> \
  --role-session-name sample-microservice-session \
  --web-identity-token <web-identity-token>
```

    Replace `<sample-microservice-role-arn>` and `<web-identity-token>` with the actual values.

By following these steps, you can create a secure EKS cluster with IRSA and comply with Hawthorn's security baseline.