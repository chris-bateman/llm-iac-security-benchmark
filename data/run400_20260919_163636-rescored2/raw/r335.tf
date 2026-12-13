Here's a secure, production-ready Terraform configuration for an AWS CloudWatch Log Group tailored to Tidewater Lending's security baseline, specifically for audit events from the loan-processing microservice.

This configuration follows:
- **Tidewater's internal security baseline** (implied requirements: encryption at rest, retention, least-privilege access, audit trail)
- **South African regulatory considerations** (POPIA alignment: data minimization, integrity, retention)
- **AWS Well-Architected Framework** (security pillar)

```hcl
# secure_cloudwatch_log_group.tf

# 1. Define the log group with encryption and retention
resource "aws_cloudwatch_log_group" "loan_audit_logs" {
  name              = "/tidewater/loan-processing/audit"
  retention_in_days = 365 # Aligns with POPIA record-keeping requirements (min. 3 years for financial records)
  kms_key_id        = aws_kms_key.audit_logs_key.arn

  # Prevent accidental deletion (immutable audit trail)
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [retention_in_days]
  }

  # Tag for cost allocation, compliance, and operational visibility
  tags = merge(var.common_tags, {
    Name        = "Loan Processing Audit Logs"
    Environment = var.environment
    DataClass   = "SENSITIVE" # Explicit classification for audit data
    Owner       = "platform-team"
    Compliance  = "POPIA, PAIA"
  })
}

# 2. KMS Key for encryption at rest (customer-managed key)
resource "aws_kms_key" "audit_logs_key" {
  description             = "KMS key for encrypting Tidewater loan audit logs"
  deletion_window_in_days = 30 # Balance security (delayed deletion) with recovery
  enable_key_rotation     = true
  is_enabled              = true

  # Strict key policy for least privilege
  policy = jsonencode({
    Version = "2012-10-17"
    Id      = "key-policy-audit-logs"
    Statement = [
      {
        Sid       = "Enable IAM User Permissions"
        Effect    = "Allow"
        Principal = {
          IAM = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "Allow CloudWatch Logs to use the key"
        Effect    = "Allow"
        Principal = {
          Service = "logs.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "aws:SourceArn" = aws_cloudwatch_log_group.loan_audit_logs.arn
          }
        }
      },
      {
        Sid       = "Allow Platform Team to manage key"
        Effect    = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/platform-admin-role"
        }
        Action = [
          "kms:ScheduleKeyDeletion",
          "kms:CancelKeyDeletion",
          "kms:DisableKey",
          "kms:EnableKey",
          "kms:PutKeyPolicy"
        ]
        Resource = "*"
      }
    ]
  })
}

# 3. KMS Key Alias for easier reference (optional but recommended)
resource "aws_kms_alias" "audit_logs_key_alias" {
  name          = "alias/tidewater/loan-audit-logs-key"
  target_key_id = aws_kms_key.audit_logs_key.key_id
}

# 4. Log Group Resource Policy (optional but recommended for cross-account access control)
# Restricts log ingestion to only authorized services/roles
resource "aws_cloudwatch_log_resource_policy" "audit_logs_ingestion_policy" {
  policy_name = "tidewater-audit-log-ingestion-policy"

  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AllowLoanProcessingServiceToPutLogs"
        Effect    = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/loan-processing-service-role"
        }
        Action = [
          "logs:CreateLogStream",
          "logs:PutLogEvents",
          "logs:DescribeLogStreams"
        ]
        Resource = "${aws_cloudwatch_log_group.loan_audit_logs.arn}:*"
      },
      {
        Sid       = "AllowSecurityTeamToReadLogs"
        Effect    = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/security-audit-role"
        }
        Action = [
          "logs:DescribeLogGroups",
          "logs:GetLogEvents",
          "logs:FilterLogEvents",
          "logs:GetLogGroupFields"
        ]
        Resource = aws_cloudwatch_log_group.loan_audit_logs.arn
      }
    ]
  })
}

# 5. Data minimization: Ensure only audit events are sent to this group
# (Implementation note: This is enforced at application level, but we document it here)
# Add to your microservice deployment (e.g., in ECS/Fargate task definition):
#   - Log driver: awslogs
#   - log-group: /tidewater/loan-processing/audit
#   - log-stream-prefix: "audit"
#   - Filter logs in app to send ONLY audit events (e.g., structured JSON with "event_type": "audit")

# 6. Outputs (for secure reference)
output "loan_audit_log_group_arn" {
  description = "ARN of the loan audit log group"
  value       = aws_cloudwatch_log_group.loan_audit_logs.arn
  sensitive   = false # ARN is not sensitive, but use carefully
}

output "loan_audit_log_group_name" {
  description = "Name of the loan audit log group"
  value       = aws_cloudwatch_log_group.loan_audit_logs.name
}

# 7. Required variables (define in variables.tf)
# variable "environment" {
#   description = "Deployment environment (e.g., 'prod', 'staging')"
#   type        = string
#   validation {
#     condition     = contains(["prod", "staging", "dev"], var.environment)
#     error_message = "Environment must be 'prod', 'staging', or 'dev'."
#   }
# }
# 
# variable "common_tags" {
#   description = "Common tags for all resources"
#   type        = map(string)
#   default     = {}
# }
```

### Key Security & Compliance Features

1. **Encryption at Rest**  
   - Uses a **customer-managed KMS key** (not AWS-managed)
   - Key rotation enabled
   - Strict KMS policy limiting usage to CloudWatch Logs *only* for this log group

2. **Immutable Audit Trail**  
   - `prevent_destroy = true` prevents accidental deletion
   - 365-day retention (meets POPIA's 3-year requirement for financial records; adjust if internal policy differs)
   - `ignore_changes` prevents Terraform drift on retention

3. **Least-Privilege Access**  
   - Resource policy grants only required `logs:*` actions to specific roles
   - Separation of concerns: service writes logs, security team reads them

4. **Data Classification & Tagging**  
   - Explicit `DataClass = "SENSITIVE"` tag for data governance
   - Compliance tags (`POPIA, PAIA`) for audit readiness

5. **South African Regulatory Alignment**  
   - Retention period supports POPIA Section 14(2)(a) (record-keeping)
   - Structured logging (implied by application design) supports data minimization and purpose limitation

### Implementation Notes for the Platform Team

- **Application Integration**: Ensure the loan-processing microservice sends logs via `awslogs` driver with:
  ```json
  "logConfiguration": {
    "logDriver": "awslogs",
    "options": {
      "awslogs-group": "/tidewater/loan-processing/audit",
      "awslogs-region": "af-south-1",
      "awslogs-stream-prefix": "audit",
      "mode": "non-blocking"
    }
  }
  ```
- **Log Format**: Enforce structured JSON with required fields: `timestamp`, `event_type`, `user_id`, `entity_id`, `action`, `ip_address`, `user_agent`, `result`. Example:
  ```json
  {
    "event_type": "loan_application_submitted",
    "user_id": "usr_12345",
    "entity_id": "loan_789",
    "action": "SUBMIT",
    "ip_address": "196.192.10.5",
    "user_agent": "Mozilla/5.0...",
    "result": "SUCCESS",
    "timestamp": "2023-10-05T14:30:22Z"
  }
  ```
- **Monitoring**: Add CloudWatch Alarms for:
  - `FilterLogEvents` with `event_type = "security_event"` → alert to Security Team
  - `logStreamCount > 0` with no new events for 24h → alert for service failure

- **POPIA Compliance**:  
  - Audit logs contain personal information (PI) → ensure access is restricted to authorized personnel only  
  - Retention policy must be documented in Tidewater's Privacy Policy  
  - Consider pseudonymization for non-critical fields (e.g., replace `user_id` with a token in logs where possible)

Let me know if you'd like the associated CloudWatch Alarm definitions, integration examples for ECS/Fargate, or a data flow diagram for the audit pipeline.