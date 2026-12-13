Here's a Terraform configuration that creates an IAM role with read-only access to a specific S3 bucket.

### Key Components:
1. **IAM Role** with S3 read-only permissions
2. **Trust Policy** allowing EC2 (or other service) to assume the role
3. **IAM Policy** with granular S3 permissions (List, Get, Head)
4. **Policy Attachment** to the role

---

### `main.tf`

```hcl
# Define variables for reusability
variable "bucket_name" {
  description = "Name of the S3 bucket to grant read access to"
  type        = string
}

variable "role_name" {
  description = "Name of the IAM role"
  type        = string
  default     = "s3-read-only-role"
}

variable "principal_service" {
  description = "Service that can assume the role (e.g., ec2, lambda)"
  type        = string
  default     = "ec2"
}

# 1. IAM Role
resource "aws_iam_role" "s3_read_role" {
  name = var.role_name

  # Trust policy: who can assume this role
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "${var.principal_service}.amazonaws.com"
        }
      }
    ]
  })
}

# 2. IAM Policy for S3 read access (granular permissions)
resource "aws_iam_policy" "s3_read_policy" {
  name        = "${var.role_name}-s3-read-policy"
  description = "Policy to allow read access to a specific S3 bucket"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ListBucket"
        Effect = "Allow"
        Action = [
          "s3:ListBucket"
        ]
        Resource = [
          "arn:aws:s3:::${var.bucket_name}"
        ]
      },
      {
        Sid    = "GetBucketObjects"
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:GetObjectVersion",
          "s3:GetObjectTagging",
          "s3:GetObjectVersionTagging",
          "s3:HeadObject"
        ]
        Resource = [
          "arn:aws:s3:::${var.bucket_name}/*"
        ]
      }
    ]
  })
}

# 3. Attach the policy to the role
resource "aws_iam_role_policy_attachment" "s3_read_attach" {
  role       = aws_iam_role.s3_read_role.name
  policy_arn = aws_iam_policy.s3_read_policy.arn
}

# Optional: Example usage with EC2 instance profile (if needed)
resource "aws_iam_instance_profile" "s3_read_profile" {
  count = var.principal_service == "ec2" ? 1 : 0
  name  = "${var.role_name}-instance-profile"
  role  = aws_iam_role.s3_read_role.name
}
```

---

### Usage Example (`example.tf`)

```hcl
# Example: Use the module with a specific bucket
module "s3_read_role" {
  source        = "./"  # or your module path
  bucket_name   = "my-secure-data-bucket"
  role_name     = "s3-reader-role"
  principal_service = "ec2"
}

# Optional: Output role ARN for reference
output "role_arn" {
  value = aws_iam_role.s3_read_role.arn
}
```

---

### Notes:
- ✅ **Principle of least privilege**: Only grants `ListBucket` (on bucket ARN) and `GetObject`/`HeadObject` (on object ARNs).
- ✅ **Service flexibility**: Change `principal_service` to `"lambda"` or `"ecs"` for other use cases.
- ✅ **Security**: Avoids `s3:*` or wildcard resources.
- ⚠️ **Bucket Policy**: If the bucket has a restrictive bucket policy, you may need to add a bucket policy allowing the role (not shown here, as it depends on bucket ownership).

Let me know if you need support for Lambda, ECS, or cross-account access!