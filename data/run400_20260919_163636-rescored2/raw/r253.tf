Sure — here’s a simple Terraform configuration that creates a CloudWatch Log Group for an application:

```hcl
terraform {
  required_version = ">= 1.3.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/app/my-application"
  retention_in_days = 14

  tags = {
    Name        = "my-application-log-group"
    Environment = "dev"
  }
}
```

### Optional variables-based version (more reusable)

```hcl
variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "log_group_name" {
  type    = string
  default = "/app/my-application"
}

variable "retention_in_days" {
  type    = number
  default = 14
}

provider "aws" {
  region = var.aws_region
}

resource "aws_cloudwatch_log_group" "app" {
  name              = var.log_group_name
  retention_in_days = var.retention_in_days
}
```

If you want, I can also generate a version with **KMS encryption**, **`skip_destroy`**, and **environment-specific naming**.