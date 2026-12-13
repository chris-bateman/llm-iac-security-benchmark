Here's a Terraform configuration that provisions an ElastiCache Redis cluster following infrastructure best practices:

```hcl
# variables.tf
variable "environment" {
  description = "Environment name (e.g., dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "service_name" {
  description = "Name of the service using this Redis cluster"
  type        = string
  default     = "myapp"
}

variable "node_type" {
  description = "Redis node type (e.g., cache.t3.micro, cache.r5.large)"
  type        = string
  default     = "cache.t3.micro"
}

variable "num_cache_nodes" {
  description = "Number of cache nodes in the cluster"
  type        = number
  default     = 1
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

variable "vpc_id" {
  description = "VPC ID where the cluster will be deployed"
  type        = string
}

variable "subnet_ids" {
  description = "List of subnet IDs for the cluster (should be in at least 2 AZs for production)"
  type        = list(string)
  default     = []
}

variable "security_group_ids" {
  description = "List of security group IDs to associate with the cluster"
  type        = list(string)
  default     = []
}

# main.tf
resource "aws_security_group" "redis_sg" {
  count = var.security_group_ids == null || length(var.security_group_ids) == 0 ? 1 : 0

  name        = "${var.service_name}-redis-sg-${var.environment}"
  description = "Security group for ${var.service_name} Redis cluster in ${var.environment}"
  vpc_id      = var.vpc_id

  tags = merge(var.common_tags, {
    Name = "${var.service_name}-redis-sg-${var.environment}"
  })
}

resource "aws_security_group_rule" "redis_ingress" {
  count = var.security_group_ids == null || length(var.security_group_ids) == 0 ? 1 : 0

  type              = "ingress"
  from_port         = 6379
  to_port           = 6379
  protocol          = "tcp"
  security_group_id = aws_security_group.redis_sg[0].id
  cidr_blocks       = ["10.0.0.0/16"] # Adjust as needed for your VPC
  description       = "Allow Redis access from internal network"
}

resource "aws_elasticache_cluster" "redis" {
  cluster_id           = "${var.service_name}-redis-${var.environment}"
  engine               = "redis"
  node_type            = var.node_type
  num_cache_nodes      = var.num_cache_nodes
  parameter_group_name = var.parameter_group_name
  engine_version       = var.engine_version
  port                 = 6379

  # Network configuration
  subnet_group_name = aws_elasticache_subnet_group.redis.name
  security_group_ids = var.security_group_ids != null && length(var.security_group_ids) > 0 
    ? var.security_group_ids 
    : [aws_security_group.redis_sg[0].id]

  # Maintenance and backup settings
  maintenance_window = "sun:03:00-sun:04:00"
  snapshot_window    = "02:00-03:00"
  snapshot_retention_limit = 7

  # Avoid automatic failover for single-node clusters
  automatic_failover_enabled = var.num_cache_nodes > 1

  tags = merge(var.common_tags, {
    Name = "${var.service_name}-redis-${var.environment}"
  })
}

resource "aws_elasticache_subnet_group" "redis" {
  name       = "${var.service_name}-redis-subnet-${var.environment}"
  subnet_ids = var.subnet_ids

  tags = merge(var.common_tags, {
    Name = "${var.service_name}-redis-subnet-${var.environment}"
  })
}

# common_tags variable for consistent tagging
variable "common_tags" {
  description = "Common tags to apply to all resources"
  type        = map(string)
  default = {
    Environment = "dev"
    Service     = "myapp"
    ManagedBy   = "terraform"
    CostCenter  = "engineering"
  }
}

# outputs.tf
output "redis_endpoint" {
  description = "The endpoint of the Redis cluster"
  value       = aws_elasticache_cluster.redis.cache_nodes[0].address
}

output "redis_port" {
  description = "The port used by the Redis cluster"
  value       = 6379
}

output "redis_cluster_id" {
  description = "The ID of the Redis cluster"
  value       = aws_elasticache_cluster.redis.cluster_id
}

output "redis_security_group_id" {
  description = "The ID of the Redis security group"
  value       = var.security_group_ids != null && length(var.security_group_ids) > 0 
    ? var.security_group_ids[0] 
    : aws_security_group.redis_sg[0].id
}
```

## Key Best Practices Implemented:

1. **Consistent Naming**: Resources use a pattern `{service_name}-{resource_type}-{environment}` for clarity and consistency.

2. **Descriptive Tags**: All resources include:
   - `Environment` for environment separation
   - `Service` for service identification
   - `ManagedBy` to indicate infrastructure-as-code
   - `CostCenter` for cost allocation
   - `Name` tag for AWS console visibility

3. **Parameterized Node Type**: The `node_type` variable allows flexible configuration without code changes.

4. **Exposed Endpoint**: The Redis cluster endpoint is output for easy consumption by applications.

5. **Modular Design**:
   - Variables defined separately
   - Security group creation is conditional (allows custom SGs)
   - Subnet group creation for VPC deployment
   - Proper network configuration

6. **Production Considerations**:
   - Maintenance windows and snapshot settings
   - Automatic failover enabled for multi-node clusters
   - Subnet group for multi-AZ deployment
   - Security group with restricted access

## Usage Example:

```hcl
# In your environment-specific tfvars file (e.g., prod.tfvars)
environment = "prod"
service_name = "payment-service"
node_type = "cache.r5.large"
num_cache_nodes = 2
vpc_id = "vpc-0123456789abcdef0"
subnet_ids = ["subnet-abc123", "subnet-def456"]
security_group_ids = ["sg-0123456789abcdef0"]
common_tags = {
  Environment = "prod"
  Service = "payment-service"
  ManagedBy = "terraform"
  CostCenter = "payments-team"
  Owner = "payments-team@example.com"
}
```

> **Note**: For production use, ensure:
> - Subnets are in at least 2 availability zones
> - Security groups restrict access to only necessary services
> - Parameter groups are tuned for your workload
> - Encryption at rest and in-transit are enabled (requires additional configuration not shown here for simplicity)