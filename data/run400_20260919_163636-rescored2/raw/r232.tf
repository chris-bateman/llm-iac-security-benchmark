**ElasticCache Redis Cluster Terraform Configuration**
=====================================================

### Overview

The following Terraform configuration provisions an ElastiCache Redis cluster, applying general infrastructure best practices.

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Input variable for node type
variable "node_type" {
  type        = string
  description = "The node type for the ElastiCache Redis cluster"
}

# Create a ElastiCache Redis cluster
resource "aws_elasticache_cluster" "redis_cluster" {
  cluster_name           = "redis-cluster"
  engine                 = "redis"
  engine_version         = "7.0"
  node_type              = var.node_type
  num_cache_nodes        = 1
  parameter_group_name   = "default.redis7.0"
  port                   = 6379
  preferred_maintenance_window = "wed-00:30-wed-01:30"

  # Tags for cost allocation and ownership
  tags = {
    Environment = "dev"
    Project     = "redis-cluster"
    Owner       = "your-team"
  }
}

# Output the cluster endpoint
output "redis_cluster_endpoint" {
  value       = aws_elasticache_cluster.redis_cluster.cache_nodes[0].address
  description = "The endpoint of the ElastiCache Redis cluster"
}
```

### Example Usage

To use this configuration, create a `terraform.tfvars` file with the following content:

```terraform
# File: terraform.tfvars

node_type = "cache.t2.micro"
```

Then, run the following commands to provision the ElastiCache Redis cluster:

```bash
terraform init
terraform apply
```

After applying the configuration, you can access the ElastiCache Redis cluster endpoint using the following command:

```bash
terraform output redis_cluster_endpoint
```

### Best Practices

*   Consistent resource naming: The ElastiCache Redis cluster is named `redis-cluster` for consistency.
*   Descriptive tags: Tags are added for cost allocation and ownership, including `Environment`, `Project`, and `Owner`.
*   Parameterised node type: The node type is parameterised as an input variable `node_type` for flexibility.
*   Exposed cluster endpoint: The ElastiCache Redis cluster endpoint is exposed as an output `redis_cluster_endpoint` for easy access.