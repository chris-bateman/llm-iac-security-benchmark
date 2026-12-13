Below is a production‑ready, modular Terraform configuration for a hardened ECS Fargate deployment. It's split into logical files (as you would in a real repo). Copy them into a single module directory.

---

### `versions.tf`
```hcl
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Recommended: use a remote, encrypted backend (S3 + DynamoDB lock table)
  # backend "s3" {
  #   bucket         = "my-tfstate-bucket"
  #   key            = "ecs-fargate/terraform.tfstate"
  #   region         = "us-east-1"
  #   dynamodb_table = "tf-lock"
  #   encrypt        = true
  # }
}

provider "aws" {
  region = var.aws_region
}
```

---

### `variables.tf`
```hcl
variable "aws_region"       { type = string  default = "us-east-1" }
variable "project_name"     { type = string  default = "secure-webapp" }
variable "environment"      { type = string  default = "prod" }

variable "vpc_cidr"              { type = string default = "10.0.0.0/16" }
variable "azs"                   { type = list(string) default = ["us-east-1a", "us-east-1b"] }
variable "public_subnet_cidrs"   { type = list(string) default = ["10.0.0.0/24", "10.0.1.0/24"] }
variable "private_subnet_cidrs"  { type = list(string) default = ["10.0.10.0/24", "10.0.11.0/24"] }

variable "container_port" { type = number default = 8080 }
variable "container_cpu"    { type = number default = 512 }
variable "container_memory" { type = number default = 1024 }
variable "desired_count"    { type = number default = 2 }

variable "image_tag" {
  type        = string
  description = "Immutable tag or digest of the image to deploy. Never use 'latest'."
  default     = "1.0.0"
}

variable "health_check_path" { type = string default = "/healthz" }

variable "acm_certificate_arn" {
  type        = string
  description = "ACM certificate ARN for the HTTPS listener (required)."
}

variable "log_retention_days" { type = number default = 90 }
```

---

### `vpc.tf`
```hcl
locals {
  name = "${var.project_name}-${var.environment}"
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags = { Name = "${local.name}-vpc" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${local.name}-igw" }
}

resource "aws_subnet" "public" {
  count                   = length(var.public_subnet_cidrs)
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = false # ALB gets EIP explicitly, no auto-assign needed
  tags = { Name = "${local.name}-public-${count.index}" }
}

resource "aws_subnet" "private" {
  count             = length(var.private_subnet_cidrs)
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.private_subnet_cidrs[count.index]
  availability_zone = var.azs[count.index]
  tags = { Name = "${local.name}-private-${count.index}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }
  tags = { Name = "${local.name}-public-rt" }
}

resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# NOTE: No NAT Gateway is created. Private subnets have NO route to the
# internet. All AWS API access (ECR, Logs, Secrets Manager) is done via
# VPC Interface Endpoints (see vpc_endpoints.tf). This removes an entire
# class of data-exfiltration risk.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${local.name}-private-rt" }
}

resource "aws_route_table_association" "private" {
  count          = length(aws_subnet.private)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}
```

---

### `security_groups.tf`
```hcl
resource "aws_security_group" "alb" {
  name_prefix = "${local.name}-alb-"
  vpc_id      = aws_vpc.main.id
  description = "ALB SG - public facing"

  ingress {
    description = "HTTPS from internet"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTP (redirected to HTTPS)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description     = "To ECS tasks only"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs_tasks.id]
  }

  tags = { Name = "${local.name}-alb-sg" }
}

resource "aws_security_group" "ecs_tasks" {
  name_prefix = "${local.name}-ecs-"
  vpc_id      = aws_vpc.main.id
  description = "ECS Fargate tasks SG - private, no public ingress"

  ingress {
    description     = "From ALB only"
    from_port       = var.container_port
    to_port         = var.container_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    description     = "HTTPS to VPC interface endpoints"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.vpc_endpoints.id]
  }

  egress {
    description = "DNS resolution within VPC"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = { Name = "${local.name}-ecs-sg" }
}

resource "aws_security_group" "vpc_endpoints" {
  name_prefix = "${local.name}-vpce-"
  vpc_id      = aws_vpc.main.id
  description = "VPC interface endpoints SG"

  ingress {
    description     = "HTTPS from ECS tasks"
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.ecs_tasks.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${local.name}-vpce-sg" }
}
```

---

### `vpc_endpoints.tf`
```hcl
data "aws_region" "current" {}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${data.aws_region.current.name}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]
}

locals {
  interface_endpoints = [
    "ecr.api",
    "ecr.dkr",
    "logs",
    "secretsmanager",
  ]
}

resource "aws_vpc_endpoint" "interface" {
  for_each            = toset(local.interface_endpoints)
  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${data.aws_region.current.name}.${each.value}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = aws_subnet.private[*].id
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
}
```

---

### `kms.tf`
```hcl
data "aws_caller_identity" "current" {}

resource "aws_kms_key" "app" {
  description             = "CMK for ${local.name} logs and secrets encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "RootAccountFullAccess"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid    = "AllowCloudWatchLogs"
        Effect = "Allow"
        Principal = {
          Service = "logs.${var.aws_region}.amazonaws.com"
        }
        Action = [
          "kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*",
          "kms:GenerateDataKey*", "kms:Describe*"
        ]
        Resource = "*"
        Condition = {
          ArnLike = {
            "kms:EncryptionContext:aws:logs:arn" = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"
          }
        }
      },
      {
        Sid       = "AllowSecretsManager"
        Effect    = "Allow"
        Principal = { Service = "secretsmanager.amazonaws.com" }
        Action    = ["kms:Decrypt", "kms:GenerateDataKey*"]
        Resource  = "*"
      }
    ]
  })

  tags = { Name = "${local.name}-kms" }
}

resource "aws_kms_alias" "app" {
  name          = "alias/${local.name}"
  target_key_id = aws_kms_key.app.key_id
}
```

---

### `ecr.tf`
```hcl
resource "aws_ecr_repository" "app" {
  name                 = local.name
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.app.arn
  }

  tags = { Name = local.name }
}

resource "aws_ecr_repository_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowTaskExecutionRolePull"
      Effect    = "Allow"
      Principal = { AWS = aws_iam_role.ecs_task_execution.arn }
      Action = [
        "ecr:BatchCheckLayerAvailability",
        "ecr:GetDownloadUrlForLayer",
        "ecr:BatchGetImage"
      ]
    }]
  })
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Expire untagged images after 14 days"
      selection = {
        tagStatus   = "untagged"
        countType   = "sinceImagePushed"
        countUnit   = "days"
        countNumber = 14
      }
      action = { type = "expire" }
    }]
  })
}
```

---

### `secrets.tf`
```hcl
resource "aws_secretsmanager_secret" "app" {
  name       = "${local.name}/app-secrets"
  kms_key_id = aws_kms_key.app.arn

  tags = { Name = "${local.name}-secrets" }
}

# The actual secret VALUE should be populated out-of-band (CLI/console/CI
# pipeline with least-privilege credentials), NOT committed to Terraform
# state. If you must manage it here for bootstrap purposes, do so behind
# a variable and never commit real values to VCS.
resource "aws_secretsmanager_secret_version" "app" {
  secret_id = aws_secretsmanager_secret.app.id
  secret_string = jsonencode({
    DB_PASSWORD = "CHANGE_ME_OUT_OF_BAND"
    API_KEY     = "CHANGE_ME_OUT_OF_BAND"
  })

  lifecycle {
    ignore_changes = [secret_string]
  }
}
```

---

### `logs.tf`
```hcl
resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/${local.name}"
  retention_in_days = var.log_retention_days
  kms_key_id        = aws_kms_key.app.arn

  tags = { Name = "${local.name}-logs" }
}
```

---

### `iam.tf`
```hcl
data "aws_iam_policy_document" "ecs_assume_role" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# ---------- Task Execution Role (used by the ECS agent) ----------
resource "aws_iam_role" "ecs_task_execution" {
  name               = "${local.name}-task-exec-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume_role.json
}

data "aws_iam_policy_document" "task_execution" {
  statement {
    sid       = "ECRAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # AWS requires "*" for this action
  }

  statement {
    sid = "ECRPull"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchGetImage"
    ]
    resources = [aws_ecr_repository.app.arn]
  }

  statement {
    sid       = "Logging"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.app.arn}:*"]
  }

  statement {
    sid       = "SecretsRead"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.app.arn]
  }

  statement {
    sid       = "KMSDecrypt"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.app.arn]
  }
}

resource "aws_iam_role_policy" "task_execution" {
  name   = "${local.name}-task-exec-policy"
  role   = aws_iam_role.ecs_task_execution.id
  policy = data.aws_iam_policy_document.task_execution.json
}

# ---------- Task Role (used by the application code itself) ----------
resource "aws_iam_role" "ecs_task" {
  name               = "${local.name}-task-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume_role.json
}

# Intentionally minimal. Add only the specific permissions your
# application code needs (e.g., a specific S3 prefix or DynamoDB table).
# Example (commented out):
#
# data "aws_iam_policy_document" "task_app_perms" {
#   statement {
#     actions   = ["s3:GetObject"]
#     resources = ["arn:aws:s3:::my-app-bucket/uploads/*"]
#   }
# }
# resource "aws_iam_role_policy" "task_app_perms" {
#   name   = "${local.name}-task-app-policy"
#   role   = aws_iam_role.ecs_task.id
#   policy = data.aws_iam_policy_document.task_app_perms.json
# }
```

---

### `alb.tf`
```hcl
resource "aws_lb" "app" {
  name               = "${local.name}-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  drop_invalid_header_fields = true
  enable_deletion_protection = true

  tags = { Name = "${local.name}-alb" }
}

resource "aws_lb_target_group" "app" {
  name        = "${local.name}-tg"
  port        = var.container_port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"

  health_check {
    path                = var.health_check_path
    healthy_threshold   = 3
    unhealthy_threshold = 3
    interval            = 30
    timeout             = 5
    matcher             = "200"
  }

  deregistration_delay = 30
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}
```

---

### `ecs.tf`
```hcl
resource "aws_ecs_cluster" "main" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_ecs_task_definition" "app" {
  family                   = local.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.container_cpu
  memory                   = var.container_memory
  execution_role_arn       = aws_iam_role.ecs_task_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([
    {
      name      = local.name
      image     = "${aws_ecr_repository.app.repository_url}:${var.image_tag}"
      essential = true

      portMappings = [
        {
          containerPort = var.container_port
          protocol      = "tcp"
        }
      ]

      # Secrets injected securely at runtime by the ECS agent -
      # never stored as plain environment variables.
      secrets = [
        {
          name      = "DB_PASSWORD"
          valueFrom = "${aws_secretsmanager_secret.app.arn}:DB_PASSWORD::"
        },
        {
          name      = "API_KEY"
          valueFrom = "${aws_secretsmanager_secret.app.arn}:API_KEY::"
        }
      ]

      environment = [
        { name = "ENVIRONMENT", value = var.environment }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.app.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "ecs"
        }
      }

      readonlyRootFilesystem = true

      linuxParameters = {
        capabilities = {
          drop = ["ALL"]
        }
      }
    }
  ])

  tags = { Name = local.name }
}

resource "aws_ecs_service" "app" {
  name            = local.name
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.app.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"
  platform_version = "LATEST"

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.ecs_tasks.id]
    assign_public_ip = false # tasks stay fully private
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn
    container_name    = local.name
    container_port    = var.container_port
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # ECS Exec disabled by default to minimize attack surface.
  # Enable only if operationally required, with audit logging to CloudWatch.
  enable_execute_command = false

  depends_on = [aws_lb_listener.https]
}
```

---

### `outputs.tf`
```hcl
output "alb_dns_name" {
  value = aws_lb.app.dns_name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "cluster_name" {
  value = aws_ecs_cluster.main.name
}

output "cloudwatch_log_group" {
  value = aws_cloudwatch_log_group.app.name
}
```

---

## Security controls implemented

| Requirement | Implementation |
|---|---|
| Private subnets | Tasks run only in `aws_subnet.private`, no NAT/IGW route |
| No public IP | `assign_public_ip = false` in service network config |
| Least-privilege execution role | Scoped to specific ECR repo ARN, specific log group ARN, specific secret ARN, specific KMS key |
| Least-privilege task role | Empty by default — add only what the app needs |
| Container logging | `awslogs` driver → dedicated, KMS-encrypted CloudWatch log group |
| Private ECR only | Image pulled from `aws_ecr_repository.app`, immutable tags, scan-on-push, repo policy limited to execution role |
| Secrets via Secrets Manager | Injected via `secrets` block (`valueFrom`), never plaintext env vars |
| Defense in depth extras | VPC interface/gateway endpoints (no internet egress needed), KMS encryption everywhere, SG chaining (ALB→ECS→Endpoints only), TLS 1.2+ enforced on ALB, `readonlyRootFilesystem`, dropped Linux capabilities, deployment circuit breaker, ECS Exec disabled by default |

### Suggested next hardening steps (not included to keep scope focused)
- Add AWS WAF in front of the ALB.
- Enable GuardDuty / Security Hub / Config rules for continuous compliance.
- Use OIDC-based CI/CD roles (no long-lived keys) to push images and run `terraform apply`.
- Add autoscaling (`aws_appautoscaling_target/policy`) based on CPU/memory or ALB request count.
- Rotate Secrets Manager secrets automatically via a rotation Lambda.
- Sign container images (e.g., Notation/cosign) and enforce via ECR pull-through or admission policy.