**EKS Cluster with Managed Node Group and OIDC Provider**
===========================================================

Below is an example Terraform configuration that provisions an EKS cluster with a managed node group and an OIDC provider for pod-level IAM.

### Prerequisites

*   AWS credentials configured on your machine
*   Terraform installed on your machine

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "eks_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name        = "eks-vpc"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Create a subnet for the EKS cluster
resource "aws_subnet" "eks_subnet" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.eks_vpc.id
  availability_zone = "us-west-2a"
  tags = {
    Name        = "eks-subnet"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Create an EKS cluster
resource "aws_eks_cluster" "eks_cluster" {
  name     = "eks-cluster"
  role_arn = aws_iam_role.eks_cluster.arn

  # Use the VPC and subnet created above
  vpc_config {
    subnet_ids = [aws_subnet.eks_subnet.id]
  }

  # Enable OIDC provider for pod-level IAM
  oidc_issuer_url = "https://oidc.eks.${aws_region}.amazonaws.com/id/${aws_eks_cluster.eks_cluster.id}"
  oidc_identity_providers {
    client_id = "sts.amazonaws.com"
    thumbprint = "a29a43b04fbeed4d0e29d519c894a19cba5e359e"
  }

  tags = {
    Name        = "eks-cluster"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Create an IAM role for the EKS cluster
resource "aws_iam_role" "eks_cluster" {
  name        = "eks-cluster-role"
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

  tags = {
    Name        = "eks-cluster-role"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Attach EKS cluster policy to the IAM role
resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.eks_cluster.name
}

# Create an IAM role for the EKS node group
resource "aws_iam_role" "eks_node_group" {
  name        = "eks-node-group-role"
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

  tags = {
    Name        = "eks-node-group-role"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Attach EKS node group policy to the IAM role
resource "aws_iam_role_policy_attachment" "eks_node_group_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.eks_node_group.name
}

# Attach EC2 container registry read-only policy to the IAM role
resource "aws_iam_role_policy_attachment" "ec2_container_registry_read_only" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.eks_node_group.name
}

# Attach EKS CNI policy to the IAM role
resource "aws_iam_role_policy_attachment" "eks_cni_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  role       = aws_iam_role.eks_node_group.name
}

# Create a security group for the EKS node group
resource "aws_security_group" "eks_node_group" {
  name        = "eks-node-group-sg"
  description = "Security group for EKS node group"
  vpc_id      = aws_vpc.eks_vpc.id

  tags = {
    Name        = "eks-node-group-sg"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Allow inbound traffic on port 22 and 80
resource "aws_security_group_rule" "eks_node_group_inbound_traffic" {
  from_port   = 0
  to_port     = 65535
  protocol    = "-1"
  cidr_blocks = ["0.0.0.0/0"]
  security_group_id = aws_security_group.eks_node_group.id
  type        = "ingress"
}

# Create a managed node group for the EKS cluster
resource "aws_eks_node_group" "eks_node_group" {
  cluster_name    = aws_eks_cluster.eks_cluster.name
  node_group_name = "eks-node-group"
  node_role_arn   = aws_iam_role.eks_node_group.arn

  # Use the security group created above
  subnet_ids = [aws_subnet.eks_subnet.id]

  scaling_config {
    desired_size = var.desired_size
    max_size     = 3
    min_size     = 1
  }

  instance_types = ["t3.medium"]

  # Use the security group created above
  security_group_ids = [aws_security_group.eks_node_group.id]

  tags = {
    Name        = "eks-node-group"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Expose the cluster endpoint as an output
output "cluster_endpoint" {
  value = aws_eks_cluster.eks_cluster.endpoint
}

# Expose the OIDC provider URL as an output
output "oidc_provider_url" {
  value = aws_eks_cluster.eks_cluster.identity[0].oidc[0].issuer
}
```

### Variables

```terraform
# File: variables.tf

variable "desired_size" {
  type        = number
  description = "The desired size of the node group"
  default     = 1
}
```

### Usage

1.  Initialize Terraform:

    ```bash
terraform init
```

2.  Apply the Terraform configuration:

    ```bash
terraform apply
```

3.  Once the infrastructure is created, you can use the `cluster_endpoint` and `oidc_provider_url` outputs to configure your Kubernetes client and authenticate with the EKS cluster.

    ```bash
terraform output
```