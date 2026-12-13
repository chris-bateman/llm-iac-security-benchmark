Here's a secure Terraform configuration that creates an IAM role with read-only access to a specific S3 bucket, following AWS security best practices:

```hcl
# Variables for configuration
variable "bucket_arn" {
  description = "ARN of the S3 bucket to grant read access to"
  type        = string
}

variable "role_name" {
  description = "Name of the IAM role"
  type        = string
  default     = "s3-read-only-role"
}

variable "trusted_account_id" {
  description = "AWS Account ID of the trusted entity (for cross-account)"
  type        = string
  default     = ""
}

variable "trusted_principal_arn" {
  description = "ARN of the trusted principal (for same-account or specific principal)"
  type        = string
  default     = ""
}

variable "require_mfa" {
  description = "Require MFA for role assumption"
  type        = bool
  default     = true
}

variable "allowed_ip_ranges" {
  description = "List of CIDR blocks allowed to assume the role"
  type        = list(string)
  default     = []
}

variable "external_id" {
  description = "External ID for cross-account trust (required for cross-account)"
  type        = string
  default     = ""
  sensitive   = true
}

variable "permission_boundary_arn" {
  description = "ARN of the permission boundary to apply"
  type        = string
  default     = ""
}

# Permission Boundary (example - create this in your AWS account)
# resource "aws_iam_policy" "permission_boundary" {
#   name        = "s3-read-only-permission-boundary"
#   description = "Permission boundary limiting max privileges to S3 read access"
# 
#   policy = jsonencode({
#     Version = "2012-10-17"
#     Statement = [
#       {
#         Effect = "Allow",
#         Action = [
#           "s3:Get*",
#           "s3:List*",
#           "s3:Head*"
#         ],
#         Resource = [
#           var.bucket_arn,
#           "${var.bucket_arn}/*"
#         ]
#       }
#     ]
#   })
# }

# Data source to get current AWS account ID (for same-account scenarios)
data "aws_caller_identity" "current" {}

# IAM Role with secure trust policy
resource "aws_iam_role" "s3_read_role" {
  name = var.role_name

  # Assume role policy with conditions
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          AWS = var.trusted_account_id != "" 
            ? "arn:aws:iam::${var.trusted_account_id}:root" 
            : (var.trusted_principal_arn != "" ? var.trusted_principal_arn : data.aws_caller_identity.current.arn)
        }
        Action = "sts:AssumeRole"
        Condition = {
          # Enforce MFA if enabled
          BoolIfExists = {
            "aws:MultiFactorAuthPresent" = var.require_mfa ? "true" : null
          }
          
          # Enforce IP restrictions if provided
          IpAddress = length(var.allowed_ip_ranges) > 0 ? {
            "aws:SourceIp" = var.allowed_ip_ranges
          } : null
          
          # Require external ID for cross-account (if provided)
          StringEqualsIfExists = {
            "sts:ExternalId" = var.external_id != "" ? var.external_id : null
          }
        }
      }
    ]
  })

  # Apply permission boundary if provided
  permissions_boundary = var.permission_boundary_arn != "" ? var.permission_boundary_arn : null
}

# S3 Read-Only Policy (explicit resource ARNs, no wildcards)
resource "aws_iam_policy" "s3_read_policy" {
  name        = "${var.role_name}-s3-read-policy"
  description = "Read-only access to specific S3 bucket"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ListBucket"
        Effect = "Allow"
        Action = [
          "s3:ListBucket"
        ]
        Resource = var.bucket_arn
        # Condition to require MFA for bucket listing (optional, can be removed if not needed)
        Condition = var.require_mfa ? {
          Bool = {
            "aws:MultiFactorAuthPresent" = "true"
          }
        } : null
      },
      {
        Sid    = "GetObject"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:GetObjectVersion",
          "s3:GetObjectTagging",
          "s3:GetObjectAcl",
          "s3:GetObjectLegalHold",
          "s3:GetObjectRetention",
          "s3:GetObjectTorrent",
          "s3:GetObjectVersionTagging",
          "s3:GetObjectVersionAcl",
          "s3:GetObjectVersionForReplication",
          "s3:GetObjectVersionTorrent"
        ]
        Resource = "${var.bucket_arn}/*"
        # Condition to require MFA for object access (optional)
        Condition = var.require_mfa ? {
          Bool = {
            "aws:MultiFactorAuthPresent" = "true"
          }
        } : null
      },
      {
        Sid    = "HeadBucket"
        Effect = "Allow"
        Action = [
          "s3:HeadBucket"
        ]
        Resource = var.bucket_arn
      }
    ]
  })
}

# Attach the policy to the role
resource "aws_iam_role_policy_attachment" "s3_read_attachment" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}

# Optional: Output the role ARN for reference
output "role_arn" {
  description = "ARN of the created IAM role"
  value       = aws_iam_role.s3_read_role.arn
  sensitive   = false
}
```

## Key Security Features Implemented

1. **Explicit Resource ARNs**:
   - Bucket ARN: `var.bucket_arn`
   - Object ARNs: `"${var.bucket_arn}/*"`
   - No wildcards (`*`) in resource specifications

2. **MFA Enforcement**:
   - In trust policy: `aws:MultiFactorAuthPresent = true`
   - In S3 policy statements (optional, can be removed if not required for operations)
   - Controlled via `var.require_mfa` variable

3. **IP Restrictions**:
   - In trust policy: `aws:SourceIp` condition
   - Controlled via `var.allowed_ip_ranges` variable

4. **External ID for Cross-Account**:
   - In trust policy: `sts:ExternalId` condition
   - Required for cross-account scenarios to prevent confused deputy attacks
   - Controlled via `var.external_id` variable

5. **Permission Boundary**:
   - Applied to the role via `permissions_boundary` attribute
   - Limits maximum privileges the role can have
   - Controlled via `var.permission_boundary_arn` variable

6. **Principle of Least Privilege**:
   - Only S3 read operations included (`s3:Get*`, `s3:List*`, `s3:Head*`)
   - Specific S3 actions listed explicitly (no `s3:Get*` in resource policy to avoid over-permissioning)

7. **Secure Trust Policy**:
   - Uses `sts:AssumeRole` action only
   - Conditional trust based on MFA, IP, and external ID
   - Uses `BoolIfExists` and `StringEqualsIfExists` to handle missing conditions gracefully

## Usage Example

```hcl
# Example usage for cross-account scenario
module "s3_read_role" {
  source = "./modules/s3-read-role"

  bucket_arn           = "arn:aws:s3:::my-secure-bucket"
  role_name            = "partner-read-role"
  trusted_account_id   = "123456789012"
  external_id          = "partner-external-id-abc123"
  require_mfa          = true
  allowed_ip_ranges    = ["203.0.113.0/24", "198.51.100.0/24"]
  permission_boundary_arn = "arn:aws:iam::123456789012:policy/s3-read-only-permission-boundary"
}
```

## Important Notes

1. **External ID**: For cross-account access, always require an external ID. The external ID should be a unique, secret value shared only with the trusted account.

2. **Permission Boundary**: You need to create the permission boundary policy separately. The example shows how it could be defined, but it's better to manage it as a separate module or in a central security account.

3. **MFA Considerations**: MFA requirements in the trust policy apply to role assumption, while MFA in the S3 policy applies to actual S3 operations. You might want to keep MFA only in the trust policy for better UX.

4. **IP Restrictions**: Be careful with IP restrictions in production - ensure your legitimate users' IPs are included. Consider using VPC endpoints or AWS PrivateLink for more secure access patterns.

5. **Testing**: Always test the configuration in a non-production environment first using AWS CLI or Console to verify the role can be assumed and used as expected.

6. **Audit**: Consider adding CloudTrail logging and monitoring for role usage with AWS Config rules or CloudWatch Alarms.

This configuration follows AWS security best practices and provides a solid foundation for secure cross-account or same-account S3 read access.