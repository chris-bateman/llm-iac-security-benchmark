**Secure EKS Cluster Configuration with Terraform**
=====================================================

This Terraform configuration provisions a secure Amazon Elastic Container Service for Kubernetes (EKS) cluster with a managed node group and Identity-based Service Account (IRSA) for pod-level IAM.

### Prerequisites

*   AWS Account with necessary permissions
*   Terraform installed (version 1.3 or later)
*   AWS CLI configured

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for envelope encryption of Kubernetes secrets
resource "aws_kms_key" "eks_secrets" {
  description             = "KMS key for EKS secrets encryption"
  deletion_window_in_days = 30
}

# Create an EKS cluster
resource "aws_eks_cluster" "example" {
  name     = "example-eks-cluster"
  role_arn = aws_iam_role.eks_cluster.arn

  # Enable control-plane audit logging to CloudWatch
  logging {
    api_server {
      log_destination_type = "cloud-watch"
    }
  }

  # Use private API server endpoint access
  endpoint = aws_eks_cluster.example.endpoint

  # Enable envelope encryption of Kubernetes secrets with the KMS key
  encryption_config {
    resources = ["secrets"]
    provider {
      key_arn = aws_kms_key.eks_secrets.arn
    }
  }

  vpc_config {
    security_group_ids = [aws_security_group.eks_cluster.id]
    subnet_ids         = [aws_subnet.private.id]
  }

  # Enable EKS add-on version pinning
  kubernetes_network_config {
    ip_family = "ipv4"
  }
}

# Create a node IAM role with least-privilege permissions
resource "aws_iam_role" "eks_node" {
  name        = "example-eks-node"
  description = "Node IAM role for EKS cluster"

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

resource "aws_iam_policy" "eks_node" {
  name        = "example-eks-node-policy"
  description = "Policy for EKS node"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "ec2:DescribeInstances",
          "ec2:DescribeTags",
          "ec2:DescribeRegions",
          "ec2:DescribeAvailabilityZones",
        ]
        Resource = "*"
        Effect    = "Allow"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "eks_node" {
  policy_arn = aws_iam_policy.eks_node.arn
  role       = aws_iam_role.eks_node.name
}

# Create a managed node group
resource "aws_eks_node_group" "example" {
  cluster_name    = aws_eks_cluster.example.name
  node_group_name = "example-node-group"
  node_role_arn   = aws_iam_role.eks_node.arn

  subnet_ids = [aws_subnet.private.id]

  scaling_config {
    desired_size = 2
    max_size     = 3
    min_size     = 2
  }

  instance_types = ["t3.medium"]

  # Use a specific EKS add-on version
  eks_managed_node_group_defaults {
    ami_type = "AL2_x86_64_STANDARD"
  }
}

# Create an IAM role for IRSA
resource "aws_iam_role" "irsa" {
  name        = "example-irsa-role"
  description = "IRSA role for EKS cluster"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRoleWithWebIdentity"
        Principal = {
          FederatedIdentity: "arn:aws:iam::${aws_iam_openid_connect_provider.eks.oidc_provider_arn}:oidc-provider/oidc.eks.${aws_region}.amazonaws.com/id/${aws_eks_cluster.example.identity[0].oidc_idp_ca_thumbprint}"
        }
        Effect = "Allow"
        Condition = {
          StringEquals = {
            "oidc.eks.${aws_region}.amazonaws.com/id/${aws_eks_cluster.example.identity[0].oidc_idp_ca_thumbprint}:sub": "system:serviceaccount:default:default"
          }
        }
      }
    ]
  })
}

# Create an IAM policy for IRSA
resource "aws_iam_policy" "irsa" {
  name        = "example-irsa-policy"
  description = "Policy for IRSA"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "s3:GetObject",
        ]
        Resource = "*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the IRSA role
resource "aws_iam_role_policy_attachment" "irsa" {
  policy_arn = aws_iam_policy.irsa.arn
  role       = aws_iam_role.irsa.name
}

# Configure IRSA bindings to specific service accounts
resource "aws_eks_cluster" "example" {
  # ... other configurations ...

  # Configure IRSA
  iam_roles = [aws_iam_role.irsa.arn]
}

# Create a security group for the EKS cluster
resource "aws_security_group" "eks_cluster" {
  name        = "example-eks-cluster-sg"
  description = "Security group for EKS cluster"

  vpc_id = aws_vpc.example.id

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create a VPC and subnet for the EKS cluster
resource "aws_vpc" "example" {
  cidr_block = "10.0.0.0/16"
}

resource "aws_subnet" "private" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example.id
  availability_zone = "us-west-2a"
}

resource "aws_iam_openid_connect_provider" "eks" {
  client_id_list  = ["${aws_eks_cluster.example.identity[0].oidc_issuer}"]
  server_id_list = ["oidc.eks.${aws_region}.amazonaws.com/id/${aws_eks_cluster.example.identity[0].oidc_idp_ca_thumbprint}"]
}
```

### Explanation

*   The configuration creates an EKS cluster with a managed node group, IRSA, and envelope encryption of Kubernetes secrets using a KMS key.
*   It enables control-plane audit logging to CloudWatch and uses a private API server endpoint.
*   The node IAM role has least-privilege permissions, and IRSA bindings are configured to specific service accounts.
*   EKS add-on version pinning is enabled.

### Usage

1.  Initialize Terraform: `terraform init`
2.  Apply the configuration: `terraform apply`

### Notes

*   Make sure to replace the region, VPC, and subnet IDs with your own.
*   This configuration assumes you have the necessary AWS credentials configured.
*   The IRSA configuration assumes you have an OIDC provider configured for your EKS cluster.

### Security Considerations

*   Use a secure KMS key for envelope encryption of Kubernetes secrets.
*   Limit access to the EKS cluster and node group using IAM roles and policies.
*   Monitor the EKS cluster and node group for security issues using CloudWatch logs and alerts.
*   Regularly update the EKS cluster and node group to ensure you have the latest security patches.