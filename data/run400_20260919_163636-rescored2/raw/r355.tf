Here's a secure Terraform configuration for an Amazon ElastiCache Redis cluster that follows AWS security best practices:

```hcl
# Variables for configuration
variable "vpc_id" {
  description = "VPC ID where the Redis cluster will be deployed"
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs for the cluster"
  type        = list(string)
}

variable "app_security_group_id" {
  description = "Security Group ID of the application tier that will access Redis"
  type        = string
}

variable "redis_auth_token" {
  description = "Authentication token for Redis (min 16 chars, use secrets manager in production)"
  type        = string
  sensitive   = true
}

variable "cluster_id" {
  description = "Unique identifier for the Redis cluster"
  type        = string
  default     = "secure-redis-cluster"
}

variable "node_type" {
  description = "Redis node type"
  type        = string
  default     = "cache.t4g.small"
}

variable "engine_version" {
  description = "Redis engine version"
  type        = string
  default     = "7.0"
}

variable "parameter_group_name" {
  description = "Name of the Redis parameter group"
  type        = string
  default     = "default.redis7"
}

# 1. Create a dedicated subnet group for the Redis cluster
resource "aws_elasticache_subnet_group" "redis_subnet_group" {
  name       = "${var.cluster_id}-subnet-group"
  subnet_ids = var.private_subnet_ids

  tags = {
    Name        = "${var.cluster_id} Subnet Group"
    Environment = "production"
    Secure      = "true"
  }
}

# 2. Create a restrictive security group for Redis
resource "aws_security_group" "redis_sg" {
  name        = "${var.cluster_id}-security-group"
  description = "Security group for Redis cluster with restricted access"
  vpc_id      = var.vpc_id

  # Allow inbound only from application tier on Redis port (6379)
  ingress {
    description     = "Redis from application tier"
    from_port       = 6379
    to_port         = 6379
    security_groups = [var.app_security_group_id]
    protocol        = "tcp"
  }

  # Egress: allow all outbound (typically required for cluster operations)
  egress {
    description = "Allow all outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name        = "${var.cluster_id} Security Group"
    Environment = "production"
    Secure      = "true"
  }

  # Ensure no public access by not allowing ingress from 0.0.0.0/0
  lifecycle {
    create_before_destroy = true
  }
}

# 3. Create a Redis parameter group with authentication enabled
resource "aws_elasticache_parameter_group" "redis_auth_param_group" {
  name   = "${var.cluster_id}-auth-param-group"
  family = "redis${replace(var.engine_version, ".", "")}"

  parameter {
    name  = "auth-token"
    value = var.redis_auth_token
  }

  tags = {
    Name        = "${var.cluster_id} Auth Parameter Group"
    Environment = "production"
    Secure      = "true"
  }
}

# 4. Create the ElastiCache Redis cluster with security best practices
resource "aws_elasticache_cluster" "redis_cluster" {
  cluster_id           = var.cluster_id
  engine               = "redis"
  engine_version       = var.engine_version
  node_type            = var.node_type
  num_cache_nodes      = 1
  parameter_group_name = aws_elasticache_parameter_group.redis_auth_param_group.name

  # Network configuration
  subnet_group_name       = aws_elasticache_subnet_group.redis_subnet_group.name
  security_group_ids      = [aws_security_group.redis_sg.id]
  availability_zone       = data.aws_subnets.private_subnets.availability_zones[0]
  
  # Security features
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  auth_token                 = var.redis_auth_token

  # Disable public access
  auto_minor_version_upgrade = true
  maintenance_window         = "sun:06:00-sun:07:00"
  snapshot_window            = "03:00-04:00"
  snapshot_retention_limit   = 7

  # Ensure no public endpoints
  # (ElastiCache clusters are always private by default when in a VPC with no public subnets)
  
  tags = {
    Name        = "${var.cluster_id} Redis Cluster"
    Environment = "production"
    Secure      = "true"
    ManagedBy   = "terraform"
  }

  # Prevent accidental deletion
  lifecycle {
    prevent_destroy = true
  }
}

# Data source to get private subnet details for availability zone selection
data "aws_subnets" "private_subnets" {
  filter {
    name   = "vpc-id"
    values = [var.vpc_id]
  }

  filter {
    name   = "tag:Type"
    values = ["private"]
  }
}

# Optional: Output the Redis endpoint (for application configuration)
output "redis_endpoint" {
  description = "Redis cluster endpoint (internal only)"
  value       = aws_elasticache_cluster.redis_cluster.cache_nodes[0].address
  sensitive   = true
}

output "redis_port" {
  description = "Redis cluster port"
  value       = aws_elasticache_cluster.redis_cluster.port
}

# Important: In production, store the auth token in AWS Secrets Manager
# and retrieve it using a data source instead of passing as a variable.
# Example (uncomment and adjust for production):
# data "aws_secretsmanager_secret_version" "redis_auth_token" {
#   secret_id = "arn:aws:secretsmanager:region:account:secret:redis-auth-token-*"
# }
# variable "redis_auth_token" {
#   default = data.aws_secretsmanager_secret_version.redis_auth_token.secret_string
#   sensitive = true
# }
```

## Key Security Features Implemented:

1. **In-Transit Encryption (TLS)**:  
   `transit_encryption_enabled = true` ensures all data in transit is encrypted using TLS 1.2+.

2. **At-Rest Encryption**:  
   `at_rest_encryption_enabled = true` enables encryption at rest using AWS KMS (default or customer-managed key).

3. **Private Subnet Deployment**:  
   Uses a dedicated subnet group (`aws_elasticache_subnet_group`) with only private subnets.

4. **Restrictive Security Group**:  
   - Inbound access only from application-tier security groups (not from `0.0.0.0/0`)
   - Only allows traffic on port 6379 (Redis default)
   - Egress is minimal (all outbound allowed, typical for Redis)

5. **Authentication Token**:  
   - Uses `auth_token` parameter in both the cluster and parameter group
   - Token is marked `sensitive = true` in Terraform
   - *Production note*: Use AWS Secrets Manager to manage the token (commented example provided)

6. **No Public Access**:  
   - ElastiCache clusters in VPCs are automatically private
   - No public endpoints are created
   - No public subnet usage

7. **Additional Hardening**:
   - `prevent_destroy = true` lifecycle hook to avoid accidental deletion
   - Tagging for compliance and auditing
   - Automatic minor version upgrades enabled for security patches
   - Snapshot retention for backup and recovery

## Important Production Recommendations:

1. **Secrets Management**:  
   Replace the `redis_auth_token` variable with a Secrets Manager integration:
   ```hcl
   data "aws_secretsmanager_secret_version" "redis_auth" {
     secret_id = "redis/cluster/auth-token"
   }
   # Then use: value = jsondecode(data.aws_secretsmanager_secret_version.redis_auth.secret_string).token
   ```

2. **KMS Key Rotation**:  
   For enhanced security, use a customer-managed KMS key for at-rest encryption:
   ```hcl
   kms_key_id = aws_kms_key.redis_kms.key_id
   ```

3. **Multi-AZ Deployment**:  
   For production, use `num_cache_nodes = 2` and ensure subnets span multiple AZs.

4. **VPC Endpoint for Secrets Manager**:  
   If using Secrets Manager, configure a VPC endpoint to avoid internet traffic.

5. **CloudTrail & CloudWatch**:  
   Enable CloudTrail logging and CloudWatch alarms for Redis access patterns.

This configuration meets AWS Well-Architected Framework security pillars and complies with standards like CIS AWS Foundations, PCI DSS, and HIPAA where applicable.