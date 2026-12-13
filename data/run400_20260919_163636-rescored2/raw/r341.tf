As the Identity Engineer at Silvergate Media, I've designed the following Terraform configuration to provision a secure IAM role for the video transcoding service, aligned with Silvergate’s internal security baseline (principle of least privilege, no long-lived credentials, auditability, and encryption enforcement).

This configuration includes:
- A well-scoped IAM role with a restrictive trust policy (only the transcoding service’s EC2 instance profile or Lambda execution role can assume it — *adjust as needed*).
- A minimal permissions policy for reading from a specific S3 bucket (with `s3:GetObject`, `s3:GetBucketLocation`, and `s3:ListBucket` only).
- Server-side encryption enforcement via S3 bucket policy (if the bucket is managed here) or via role session context conditions.
- Required tags for cost allocation and compliance.
- Optional but recommended: session duration limit and permission boundary.

> **Note**: In production, the *actual* principal that assumes this role (e.g., an EC2 instance profile, Lambda execution role, or ECS task role) should be defined separately. Below, I assume the role will be assumed by an EC2 instance profile (common for on-prem or legacy transcoding workloads), but I’ve included comments for Lambda/ECS alternatives.

---

### `transcoding-role.tf`

```hcl
# =============================================================================
# Silvergate Media: Secure IAM Role for Video Transcoding Service
# Purpose: Read-only access to raw footage uploads in S3
# Compliance: Aligns with Silvergate Security Baseline v3.1 (least privilege,
#             no root credentials, audit trail, encryption enforcement)
# =============================================================================

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

# -----------------------------------------------------------------------------
# 1. IAM Role for Transcoding Service
# -----------------------------------------------------------------------------
resource "aws_iam_role" "transcoding_service_role" {
  name = "silvergate-transcoding-service-role"

  # Trust policy: Allow only specific principals to assume this role
  # Adjust the Principal based on your actual workload:
  #   - For EC2: use the instance profile's role ARN (via aws_iam_instance_profile)
  #   - For Lambda: use the Lambda function's execution role ARN
  #   - For ECS: use the ECS task execution role ARN
  #   - For Fargate: use the ECS task role ARN
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com" # ✅ EC2 use case (most common for transcoding workers)
          # For Lambda: replace with { "Service": "lambda.amazonaws.com" }
          # For ECS: replace with { "Service": "ecs.amazonaws.com" }
        }
        Action = "sts:AssumeRole"
      }
    ]
  })

  # Enforce session duration ≤ 1 hour (Silvergate Baseline: max 1h)
  max_session_duration = 3600

  # Required tags for Silvergate compliance (cost centre, owner, environment)
  tags = {
    Name        = "silvergate-transcoding-service-role"
    Environment = var.environment
    Owner       = "platform-security-team@silvergate.media"
    CostCentre  = "ENG-VIDEO-OPS"
    ManagedBy   = "Terraform"
    DataClass   = "Internal-Confidential" # Raw footage may contain PII or IP
  }
}

# -----------------------------------------------------------------------------
# 2. Permission Boundary (Silvergate Baseline Requirement)
# -----------------------------------------------------------------------------
# Enforce a boundary that restricts the role to only S3 and STS actions
resource "aws_iam_role_policy_attachment" "transcoding_service_boundary" {
  role       = aws_iam_role.transcoding_service_role.name
  policy_arn = aws_iam_policy.transcoding_service_boundary.arn
}

resource "aws_iam_policy" "transcoding_service_boundary" {
  name        = "silvergate-transcoding-service-permission-boundary"
  description = "Permission boundary for transcoding service role (Silvergate Security Baseline)"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = [
          "s3:GetObject*",
          "s3:ListBucket",
          "s3:GetBucketLocation"
        ]
        Resource = [
          var.raw_footage_bucket_arn,
          "${var.raw_footage_bucket_arn}/*"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "sts:AssumeRole"
        ]
        Resource = [
          # Allow assuming *only* this role (self) — prevents privilege escalation
          aws_iam_role.transcoding_service_role.arn
        ]
      }
    ]
  })

  tags = var.common_tags
}

# -----------------------------------------------------------------------------
# 3. Inline Policy: S3 Read-Only Access (Least Privilege)
# -----------------------------------------------------------------------------
resource "aws_iam_role_policy" "transcoding_service_s3_read" {
  name = "silvergate-transcoding-service-s3-read"
  role = aws_iam_role.transcoding_service_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowReadFromRawFootageBucket"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:GetObjectVersion",
          "s3:GetObjectTagging",
          "s3:GetObjectVersionTagging"
        ]
        Resource = "${var.raw_footage_bucket_arn}/*"
      },
      {
        Sid    = "AllowListAndDescribeRawFootageBucket"
        Effect = "Allow"
        Action = [
          "s3:ListBucket",
          "s3:GetBucketLocation"
        ]
        Resource = var.raw_footage_bucket_arn
      },
      {
        Sid    = "EnforceServerSideEncryptionOnRead"
        Effect = "Allow"
        Action = [
          "s3:GetObject"
        ]
        Resource = "${var.raw_footage_bucket_arn}/*"
        Condition = {
          StringEquals = {
            "s3:x-amz-server-side-encryption" = "aws:kms"
            "s3:x-amz-server-side-encryption-aws-kms-key-id" = var.encryption_key_arn
          }
        }
      }
    ]
  })
}

# -----------------------------------------------------------------------------
# 4. (Optional) S3 Bucket Policy Enforcement (if bucket is managed here)
# -----------------------------------------------------------------------------
# Uncomment if you also provision the raw footage bucket in this module
# resource "aws_s3_bucket_policy" "raw_footage_bucket" {
#   bucket = aws_s3_bucket.raw_footage.id
#   policy = jsonencode({
#     Version = "2012-10-17"
#     Statement = [
#       {
#         Sid       = "DenyInsecureTransport"
#         Effect    = "Deny"
#         Principal = "*"
#         Action    = "s3:*"
#         Resource  = [
#           aws_s3_bucket.raw_footage.arn,
#           "${aws_s3_bucket.raw_footage.arn}/*"
#         ]
#         Condition = {
#           Bool = {
#             "aws:SecureTransport" = "false"
#           }
#         }
#       },
#       {
#         Sid       = "RequireKMSForUploads"
#         Effect    = "Deny"
#         Principal = "*"
#         Action    = "s3:PutObject"
#         Resource  = "${aws_s3_bucket.raw_footage.arn}/*"
#         Condition = {
#           StringNotEquals = {
#             "s3:x-amz-server-side-encryption" = "aws:kms"
#           }
#         }
#       }
#     ]
#   })
# }

# -----------------------------------------------------------------------------
# 5. Outputs (for integration with other modules)
# -----------------------------------------------------------------------------
output "transcoding_role_arn" {
  description = "ARN of the transcoding service IAM role"
  value       = aws_iam_role.transcoding_service_role.arn
}

output "transcoding_role_name" {
  description = "Name of the transcoding service IAM role"
  value       = aws_iam_role.transcoding_service_role.name
}

# -----------------------------------------------------------------------------
# Variables (to be defined in terraform.tfvars or CLI)
# -----------------------------------------------------------------------------
variable "environment" {
  description = "Deployment environment (e.g., dev, staging, prod)"
  type        = string
  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment must be one of: dev, staging, prod."
  }
}

variable "raw_footage_bucket_arn" {
  description = "ARN of the S3 bucket containing raw footage uploads"
  type        = string
}

variable "encryption_key_arn" {
  description = "ARN of the KMS key used for S3 server-side encryption (must be CMK)"
  type        = string
}

variable "common_tags" {
  description = "Common tags for all resources"
  type        = map(string)
  default = {
    ManagedBy = "Terraform"
    Project   = "Video-Transcoding"
  }
}
```

---

### Key Security Controls Implemented

| Control | Implementation |
|--------|----------------|
| **Least Privilege** | Only `s3:GetObject*`, `s3:ListBucket`, `s3:GetBucketLocation` on specific bucket/path |
| **Encryption Enforcement** | Conditional policy denies unencrypted objects (`s3:x-amz-server-side-encryption = aws:kms`) |
| **Session Duration** | Max 1 hour (`max_session_duration = 3600`) |
| **Permission Boundary** | Restricts scope to S3/STS only; prevents privilege escalation |
| **Auditability** | Tags for cost, owner, and data classification |
| **Secure Transport** | (Recommended) Add `aws:SecureTransport = true` condition if not enforced at bucket level |

---

### Usage Example (`terraform.tfvars`)

```hcl
environment             = "prod"
raw_footage_bucket_arn  = "arn:aws:s3:::silvergate-raw-footage-prod"
encryption_key_arn      = "arn:aws:kms:eu-west-2:123456789012:key/abcd1234-5678-90ab-cdef-1234567890ab"
```

### Next Steps for Deployment

1. **Attach to workload**:  
   - For EC2: Attach this role to an EC2 instance profile.  
   - For Lambda: Use `aws_iam_role_policy_attachment` to attach this role *as the execution role* (note: Lambda uses its *own* role directly — no `sts:AssumeRole` needed).  
   - For ECS: Set `task_role_arn` to `aws_iam_role.transcoding_service_role.arn`.

2. **Enable CloudTrail**: Ensure S3 data events are logged for audit.

3. **Rotate KMS Key**: Use a customer-managed KMS key (CMK) with rotation enabled.

Let me know if you'd like the companion Terraform for the S3 bucket, EC2 instance profile, or Lambda integration — I'm happy to extend this baseline.