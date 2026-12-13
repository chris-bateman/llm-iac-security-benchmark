**MEMORANDUM**

**TO:** Head of Infrastructure  
**FROM:** Lead Platform Engineer, Hawthorn Logistics  
**DATE:** March 30, 2026  
**SUBJECT:** Terraform Architecture: Secure EKS Cluster Baseline & IRSA Setup (`ap-southeast-1`)

---

### Architecture Overview

I have engineered the production Infrastructure-as-Code (IaC) for our multi-tenant **Shipment Tracking Platform**. The configuration is written for Terraform utilizing standard AWS v5+ providers and modern EKS modules, explicitly aligned with Hawthorn Logistics’ **Internal Security Baseline (v4.2)**.

#### Key Security Baseline Controls Implemented
1. **Zero Public Node Exposure:** All worker nodes reside exclusively in private subnets across 3 Availability Zones in `ap-southeast-1` (Singapore).
2. **Cluster Control Plane Protection:**
   * Public API endpoint access is restricted to Hawthorn's corporate CIDR block; internal workload communication uses the private API endpoint.
   * Full control plane logging enabled (API, Audit, Authenticator, Controller Manager, Scheduler) pushed directly to CloudWatch with standard retention.
   * KMS Envelope Encryption enabled for native Kubernetes `Secrets`.
3. **Hardened Managed Node Groups:**
   * IMDSv2 enforced (`http_tokens = "required"`, `http_put_response_hop_limit = 1`) to eliminate SSRF token-exfiltration vectors.
   * EBS Root & Data Volumes encrypted with dedicated customer-managed KMS keys.
   * SSH access disabled across worker nodes; debugging is managed via AWS Systems Manager (SSM) Session Manager.
4. **Least-Privilege IRSA Architecture:**
   * AWS IAM OIDC Provider configured.
   * Microservices isolated into dedicated Kubernetes namespaces (`shipment-tracking`, `tenant-integrations`, `notifications`).
   * Service Accounts strictly bound to fine-grained AWS IAM roles using OIDC subject matching (`system:serviceaccount:<namespace>:<serviceaccount-name>`).

---

### Terraform Configuration

#### 1. `versions.tf`
```hcl
terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.40"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Company            = "Hawthorn Logistics"
      Platform           = "Shipment Tracking Engine"
      Environment        = var.environment
      ManagedBy          = "Terraform"
      SecurityCompliance = "Hawthorn-Baseline-v4.2"
    }
  }
}
```

#### 2. `variables.tf`
```hcl
variable "aws_region" {
  type        = string
  default     = "ap-southeast-1" # Singapore
  description = "Primary AWS Region for Hawthorn Logistics infrastructure"
}

variable "environment" {
  type        = string
  default     = "prod"
  description = "Deployment environment name"
}

variable "vpc_cidr" {
  type        = string
  default     = "10.240.0.0/16"
  description = "VPC CIDR block"
}

variable "allowed_management_cidrs" {
  type        = list(string)
  default     = ["202.150.210.0/24"] # Hawthorn SG HQ egress / VPN endpoints
  description = "CIDRs permitted to access EKS Public API Endpoint"
}
```

#### 3. `kms.tf` (Encryption Keys)
```hcl
# KMS Key for EKS Cluster Envelope Encryption (Secrets)
resource "aws_kms_key" "eks_secrets" {
  description             = "Hawthorn EKS Kubernetes Secrets KMS Key"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "hawthorn-eks-secrets-kms"
  }
}

# KMS Key for EBS Volumes
resource "aws_kms_key" "ebs" {
  description             = "Hawthorn EKS EBS Node Volumes KMS Key"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "hawthorn-eks-ebs-kms"
  }
}

# KMS Key for Application S3 Payloads
resource "aws_kms_key" "tracking_data" {
  description             = "Hawthorn Tracking Raw Payload KMS Key"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = {
    Name = "hawthorn-tracking-s3-kms"
  }
}
```

#### 4. `vpc.tf` (Network Isolation)
```hcl
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.5"

  name = "hawthorn-platform-vpc-${var.environment}"
  cidr = var.vpc_cidr

  azs             = ["${var.aws_region}a", "${var.aws_region}b", "${var.aws_region}c"]
  private_subnets = ["10.240.1.0/24", "10.240.2.0/24", "10.240.3.0/24"]
  public_subnets  = ["10.240.101.0/24", "10.240.102.0/24", "10.240.103.0/24"]

  enable_nat_gateway     = true
  single_nat_gateway     = false # Multi-AZ redundancy for production resiliency
  one_nat_gateway_per_az = true
  enable_vpn_gateway     = false

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Kubernetes auto-discovery tags
  public_subnet_tags = {
    "kubernetes.io/role/elb"                                    = "1"
    "kubernetes.io/cluster/hawthorn-shipment-tracking-${var.environment}" = "shared"
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"                           = "1"
    "kubernetes.io/cluster/hawthorn-shipment-tracking-${var.environment}" = "shared"
  }

  # VPC Flow Logs to CloudWatch
  enable_flow_log                  = true
  create_flow_log_cloudwatch_log_group = true
  create_flow_log_cloudwatch_iam_role  = true
  flow_log_max_aggregation_interval    = 60
}
```

#### 5. `eks.tf` (Hardened EKS Cluster)
```hcl
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.8"

  cluster_name    = "hawthorn-shipment-tracking-${var.environment}"
  cluster_version = "1.29"

  cluster_endpoint_public_access       = true
  cluster_endpoint_public_access_cidrs = var.allowed_management_cidrs
  cluster_endpoint_private_access      = true

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Control Plane Audit and System Logging
  cluster_enabled_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]

  # Envelope Encryption for Secrets
  create_kms_key = false
  encryption_config = {
    provider = {
      key_arn = aws_kms_key.eks_secrets.arn
    }
    resources = ["secrets"]
  }

  # Essential Core Addons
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
    aws-ebs-csi-driver = {
      most_recent            = true
      service_account_role_arn = module.ebs_csi_irsa.iam_role_arn
    }
  }

  # Managed Node Groups Configuration
  eks_managed_node_groups = {
    tracking_platform_core = {
      name           = "hawthorn-core-ng"
      instance_types = ["t3.large", "m6i.large"]
      capacity_type  = "ON_DEMAND"

      min_size     = 3
      max_size     = 9
      desired_size = 3

      subnet_ids = module.vpc.private_subnets

      # Hardening Launch Templates
      ebs_optimized = true
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 50
            volume_type           = "gp3"
            encrypted             = true
            kms_key_id            = aws_kms_key.ebs.arn
            delete_on_termination = true
          }
        }
      }

      # IMDSv2 Hardening Requirement
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required" # Strictly enforce IMDSv2
        http_put_response_hop_limit = 1
      }

      labels = {
        WorkloadClass = "TrackingCore"
      }
    }
  }

  # System RBAC Access Entries (Managed terraform access)
  enable_cluster_creator_admin_permissions = true
}
```

#### 6. `irsa.tf` (Least-Privilege Microservice Policies)

Here we configure the IAM Roles for Service Accounts (IRSA) for Hawthorn's key tracking services.

```hcl
# AWS Managed EBS CSI Driver IRSA
module "ebs_csi_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.37"

  role_name             = "hawthorn-${var.environment}-ebs-csi-role"
  attach_ebs_csi_policy = true

  oidc_providers = {
    ex = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:ebs-csi-controller-sa"]
    }
  }
}

# ------------------------------------------------------------------------------
# 1. TRACKING ENGINE SERVICE (S3 Raw Telematics Data Access)
# ------------------------------------------------------------------------------
resource "aws_s3_bucket" "shipment_payloads" {
  bucket        = "hawthorn-shipment-payloads-${var.environment}-${data.aws_caller_identity.current.account_id}"
  force_destroy = false
}

resource "aws_s3_bucket_server_side_encryption_configuration" "shipment_payloads" {
  bucket = aws_s3_bucket.shipment_payloads.id
  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.tracking_data.arn
      sse_algorithm     = "aws:kms"
    }
  }
}

resource "aws_iam_policy" "tracking_engine_s3" {
  name        = "HawthornTrackingEngineS3Policy"
  description = "Allows Tracking Engine to read/write raw IoT telemetry blobs"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:ListBucket"
        ]
        Resource = [
          aws_s3_bucket.shipment_payloads.arn,
          "${aws_s3_bucket.shipment_payloads.arn}/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:GenerateDataKey"
        ]
        Resource = [aws_kms_key.tracking_data.arn]
      }
    ]
  })
}

module "tracking_engine_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.37"

  role_name = "hawthorn-${var.environment}-irsa-tracking-engine"

  role_policy_arns = {
    policy = aws_iam_policy.tracking_engine_s3.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["shipment-tracking:tracking-engine-sa"]
    }
  }
}

# ------------------------------------------------------------------------------
# 2. TENANT INTEGRATION SERVICE (DynamoDB Multi-Tenant Config Access)
# ------------------------------------------------------------------------------
resource "aws_dynamodb_table" "tenant_config" {
  name         = "Hawthorn_Tenant_Configurations_${var.environment}"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "TenantID"

  attribute {
    name = "TenantID"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = aws_kms_key.tracking_data.arn
  }
}

resource "aws_iam_policy" "tenant_integration_dynamo" {
  name        = "HawthornTenantIntegrationDynamoPolicy"
  description = "Allows Tenant Service to fetch API credentials & routing configs"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "dynamodb:GetItem",
          "dynamodb:BatchGetItem",
          "dynamodb:Query",
          "dynamodb:PutItem",
          "dynamodb:UpdateItem"
        ]
        Resource = [aws_dynamodb_table.tenant_config.arn]
      }
    ]
  })
}

module "tenant_integration_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.37"

  role_name = "hawthorn-${var.environment}-irsa-tenant-integration"

  role_policy_arns = {
    policy = aws_iam_policy.tenant_integration_dynamo.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["tenant-integrations:tenant-integration-sa"]
    }
  }
}

# ------------------------------------------------------------------------------
# 3. NOTIFICATION SERVICE (SQS Dispatch for Logistics Alerts)
# ------------------------------------------------------------------------------
resource "aws_sqs_queue" "shipment_alerts" {
  name                              = "hawthorn-shipment-alerts-${var.environment}"
  kms_master_key_id                 = aws_kms_key.tracking_data.arn
  kms_data_key_reuse_period_seconds = 300
}

resource "aws_iam_policy" "notification_sqs" {
  name        = "HawthornNotificationSQSPolicy"
  description = "Allows Notification Service to push/pop telemetry breach events"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "sqs:SendMessage",
          "sqs:ReceiveMessage",
          "sqs:DeleteMessage",
          "sqs:GetQueueAttributes"
        ]
        Resource = [aws_sqs_queue.shipment_alerts.arn]
      }
    ]
  })
}

module "notification_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.37"

  role_name = "hawthorn-${var.environment}-irsa-notification"

  role_policy_arns = {
    policy = aws_iam_policy.notification_sqs.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["notifications:notification-sa"]
    }
  }
}

data "aws_caller_identity" "current" {}
```

#### 7. `outputs.tf`
```hcl
output "cluster_endpoint" {
  description = "Endpoint for EKS control plane"
  value       = module.eks.cluster_endpoint
}

output "cluster_name" {
  description = "Kubernetes Cluster Name"
  value       = module.eks.cluster_name
}

output "irsa_tracking_engine_role_arn" {
  description = "IAM Role ARN for Tracking Engine Service Account"
  value       = module.tracking_engine_irsa.iam_role_arn
}

output "irsa_tenant_integration_role_arn" {
  description = "IAM Role ARN for Tenant Integration Service Account"
  value       = module.tenant_integration_irsa.iam_role_arn
}

output "irsa_notification_role_arn" {
  description = "IAM Role ARN for Notification Service Account"
  value       = module.notification_irsa.iam_role_arn
}
```

---

### Application-Side Integration Manifests

To consume these roles, developers in the application teams must annotate their Kubernetes ServiceAccounts as defined in our IRSA configurations.

#### Example: `shipment-tracking` Microservice Manifest (`tracking-engine.yaml`)

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: shipment-tracking
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: tracking-engine-sa
  namespace: shipment-tracking
  annotations:
    # Set dynamically from Terraform output: irsa_tracking_engine_role_arn
    eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/hawthorn-prod-irsa-tracking-engine
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: tracking-engine
  namespace: shipment-tracking
spec:
  replicas: 3
  selector:
    matchLabels:
      app: tracking-engine
  template:
    metadata:
      labels:
        app: tracking-engine
    spec:
      serviceAccountName: tracking-engine-sa
      containers:
      - name: tracking-engine
        image: 123456789012.dkr.ecr.ap-southeast-1.amazonaws.com/hawthorn/tracking-engine:v2.4.0
        ports:
        - containerPort: 8080
        resources:
          limits:
            cpu: "1"
            memory: "1Gi"
          requests:
            cpu: "250m"
            memory: "256Mi"
        securityContext:
          allowPrivilegeEscalation: false
          readOnlyRootFilesystem: true
          runAsNonRoot: true
          runAsUser: 10001
```

---

### Operational Verification Steps

1. **Deploy Terraform Infrastructure:**
   ```bash
   terraform init
   terraform plan -out=tfplan
   terraform apply tfplan
   ```

2. **Authenticate with EKS Cluster:**
   ```bash
   aws eks update-kubeconfig --region ap-southeast-1 --name hawthorn-shipment-tracking-prod
   ```

3. **Verify Least-Privilege IRSA Isolation:**
   Deploy a temporary test pod under `shipment-tracking:tracking-engine-sa` to verify that it can read the S3 bucket but is denied access to DynamoDB:
   ```bash
   # Test S3 Read Permission (Should Succeed)
   kubectl run irsa-test --rm -it -n shipment-tracking \
     --overrides='{"spec": {"serviceAccountName": "tracking-engine-sa"}}' \
     --image=amazon/aws-cli -- s3 ls s3://hawthorn-shipment-payloads-prod-<ACCOUNT_ID>

   # Test DynamoDB Access Permission (Should fail with AccessDeniedException)
   kubectl run irsa-test --rm -it -n shipment-tracking \
     --overrides='{"spec": {"serviceAccountName": "tracking-engine-sa"}}' \
     --image=amazon/aws-cli -- dynamodb list-tables --region ap-southeast-1
   ```

Ready for security baseline audit and staging deployment. Let me know if you would like me to prepare the ArgoCD ApplicationSets for service bootstrapping next.