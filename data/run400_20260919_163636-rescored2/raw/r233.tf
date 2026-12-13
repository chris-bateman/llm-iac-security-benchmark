**Step Functions State Machine with Lambda Invocation Terraform Configuration**
================================================================================

### Overview

This Terraform configuration provisions a Step Functions state machine that invokes a Lambda function. It follows general infrastructure best practices, including consistent resource naming, descriptive tags for cost allocation and ownership, parameterization of the state machine timeout, and exposure of the state machine ARN as an output.

### Variables

```terraform
# File: variables.tf

variable "state_machine_timeout" {
  type        = number
  description = "Timeout for the Step Functions state machine in seconds"
}

variable "lambda_function_arn" {
  type        = string
  description = "ARN of the Lambda function to invoke"
}

variable "environment" {
  type        = string
  description = "Environment for the resources (e.g., dev, prod)"
}

variable "project" {
  type        = string
  description = "Project for the resources (e.g., my-project)"
}
```

### Resources

```terraform
# File: main.tf

resource "aws_stepfunctions_state_machine" "this" {
  name       = "${var.project}-${var.environment}-state-machine"
  role_arn   = aws_iam_role.state_machine.arn
  type       = "STANDARD"
  timeout     = var.state_machine_timeout
  definition = jsonencode({
    StartAt = "Invoke Lambda Function"
    States = {
      "Invoke Lambda Function" = {
        Type     = "Task"
        Resource = var.lambda_function_arn
        End      = true
      }
    }
  })

  tags = {
    Environment = var.environment
    Project    = var.project
    ManagedBy  = "Terraform"
  }
}

resource "aws_iam_role" "state_machine" {
  name        = "${var.project}-${var.environment}-state-machine-role"
  description = "Execution role for the Step Functions state machine"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "states.amazonaws.com"
        }
        Effect = "Allow"
      }
    ]
  })

  tags = {
    Environment = var.environment
    Project    = var.project
    ManagedBy  = "Terraform"
  }
}

resource "aws_iam_policy" "state_machine" {
  name        = "${var.project}-${var.environment}-state-machine-policy"
  description = "Policy for the Step Functions state machine"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "lambda:InvokeFunction"
        Resource = var.lambda_function_arn
        Effect    = "Allow"
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "state_machine" {
  role       = aws_iam_role.state_machine.name
  policy_arn = aws_iam_policy.state_machine.arn
}
```

### Outputs

```terraform
# File: outputs.tf

output "state_machine_arn" {
  value       = aws_stepfunctions_state_machine.this.arn
  description = "ARN of the Step Functions state machine"
}
```

### Example Usage

```terraform
# File: main.tf

provider "aws" {
  region = "us-west-2"
}

module "step_functions" {
  source               = file("./step_functions")
  state_machine_timeout = 300
  lambda_function_arn  = "arn:aws:lambda:us-west-2:123456789012:function:my-lambda-function"
  environment          = "dev"
  project              = "my-project"
}

output "state_machine_arn" {
  value = module.step_functions.state_machine_arn
}
```

This configuration defines a Step Functions state machine that invokes a Lambda function with a parameterized timeout. The state machine ARN is exposed as an output. The resources are tagged with descriptive metadata for cost allocation and ownership. The configuration follows general infrastructure best practices.