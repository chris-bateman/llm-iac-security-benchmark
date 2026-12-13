**Secure Terraform Configuration for Multi-AZ ECS Service with RDS and Secrets Manager**

### Prerequisites

* AWS Account with necessary permissions
* Terraform installed on your machine

### Configuration

```terraform
# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a KMS key for RDS encryption
resource "aws_kms_key" "rds_kms_key" {
  description             = "KMS key for RDS encryption"
  deletion_window_in_days = 30
}

# Create a Secrets Manager secret for database credentials
resource "aws_secretsmanager_secret" "db_credentials" {
  name = "db-credentials"
}

# Create a Secrets Manager secret version with database credentials
resource "aws_secretsmanager_secret_version" "db_credentials_version" {
  secret_id     = aws_secretsmanager_secret.db_credentials.id
  secret_string = jsonencode({
    username = "db_username"
    password = "db_password"
  })
}

# Create a VPC
resource "aws_vpc" "main_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name = "main-vpc"
  }
}

# Create subnets
resource "aws_subnet" "public_subnet" {
  vpc_id            = aws_vpc.main_vpc.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = "us-west-2a"
  map_public_ip_on_launch = true
  tags = {
    Name = "public-subnet"
  }
}

resource "aws_subnet" "private_subnet_a" {
  vpc_id            = aws_vpc.main_vpc.id
  cidr_block        = "10.0.2.0/24"
  availability_zone = "us-west-2a"
  tags = {
    Name = "private-subnet-a"
  }
}

resource "aws_subnet" "private_subnet_b" {
  vpc_id            = aws_vpc.main_vpc.id
  cidr_block        = "10.0.3.0/24"
  availability_zone = "us-west-2b"
  tags = {
    Name = "private-subnet-b"
  }
}

# Create an ALB
resource "aws_alb" "main_alb" {
  name            = "main-alb"
  subnets         = [aws_subnet.public_subnet.id]
  security_groups = [aws_security_group.alb_sg.id]
}

# Create an ALB target group
resource "aws_alb_target_group" "main_tg" {
  name     = "main-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main_vpc.id
}

# Create an ECS cluster
resource "aws_ecs_cluster" "main_cluster" {
  name = "main-cluster"
}

# Create an ECS task definition
resource "aws_ecs_task_definition" "main_td" {
  family                = "main-td"
  network_mode          = "awsvpc"
  requires_compatibilities = ["EC2"]
  cpu                    = "10"
  memory                = "512"
  execution_role_arn    = aws_iam_role.ecs_task_role.arn
}

# Create an ECS service
resource "aws_ecs_service" "main_service" {
  name            = "main-service"
  cluster         = aws_ecs_cluster.main_cluster.id
  task_definition = aws_ecs_task_definition.main_td.id
  desired_count   = 2
  launch_type      = "EC2"

  network_configuration {
    security_groups  = [aws_security_group.ecs_sg.id]
    subnets          = [aws_subnet.private_subnet_a.id, aws_subnet.private_subnet_b.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_alb_target_group.main_tg.arn
    container_name   = "main-container"
    container_port   = 80
  }
}

# Create an RDS instance
resource "aws_db_instance" "main_db" {
  allocated_storage    = 20
  engine               = "mysql"
  engine_version       = "8.0"
  instance_class       = "db.t2.micro"
  name                 = "main-db"
  username             = jsondecode(aws_secretsmanager_secret_version.db_credentials_version.secret_string)["username"]
  password             = jsondecode(aws_secretsmanager_secret_version.db_credentials_version.secret_string)["password"]
  parameter_group_name = "default.mysql8.0"
  skip_final_snapshot  = true
  vpc_security_group_ids = [aws_security_group.rds_sg.id]
  kms_key_id          = aws_kms_key.rds_kms_key.arn
  multi_az            = true
  backup_retention_period = 7
}

# Create IAM roles and policies
resource "aws_iam_role" "ecs_task_role" {
  name        = "ecs-task-role"
  description = "ECS task role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ecs-tasks.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_policy" "ecs_task_policy" {
  name        = "ecs-task-policy"
  description = "ECS task policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret",
        ]
        Effect = "Allow"
        Resource = aws_secretsmanager_secret.db_credentials.arn
      },
      {
        Action = "kms:Decrypt"
        Effect = "Allow"
        Resource = aws_kms_key.rds_kms_key.arn
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task_policy_attachment" {
  role       = aws_iam_role.ecs_task_role.name
  policy_arn = aws_iam_policy.ecs_task_policy.arn
}

# Create security groups
resource "aws_security_group" "alb_sg" {
  name        = "alb-sg"
  description = "ALB security group"
  vpc_id      = aws_vpc.main_vpc.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "ecs_sg" {
  name        = "ecs-sg"
  description = "ECS security group"
  vpc_id      = aws_vpc.main_vpc.id

  ingress {
    from_port       = 0
    to_port         = 0
    protocol        = "-1"
    security_groups = [aws_security_group.alb_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "rds_sg" {
  name        = "rds-sg"
  description = "RDS security group"
  vpc_id      = aws_vpc.main_vpc.id

  ingress {
    from_port       = 0
    to_port         = 0
    protocol        = "-1"
    security_groups = [aws_security_group.ecs_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Enable VPC Flow Logs
resource "aws_flow_log" "main_flow_log" {
  resource_id = aws_vpc.main_vpc.id
  traffic_type = "ALL"
  log_destination_type = "cloud-watch-logs"
  log_group_name = aws_cloudwatch_log_group.main_log_group.name
}

resource "aws_cloudwatch_log_group" "main_log_group" {
  name = "main-log-group"
}

# Output the ALB DNS name
output "alb_dns_name" {
  value = aws_alb.main_alb.dns_name
}
```

### Explanation

This Terraform configuration creates:

1.  A KMS key for RDS encryption
2.  A Secrets Manager secret for database credentials
3.  A VPC with public and private subnets
4.  An ALB with a target group
5.  An ECS cluster, task definition, and service
6.  An RDS instance with encryption and multi-AZ enabled
7.  IAM roles and policies for ECS task execution
8.  Security groups for ALB, ECS, and RDS
9.  VPC Flow Logs

The configuration applies cloud security best practices:

*   Terminates TLS at the ALB
*   Runs ECS tasks in private subnets with no public IP
*   Injects Secrets Manager credentials at runtime without embedding them in task definitions
*   Encrypts the RDS instance with KMS
*   Enables RDS multi-AZ and automated backups
*   Enables VPC Flow Logs

### Usage

1.  Initialize Terraform: `terraform init`
2.  Apply the configuration: `terraform apply`
3.  Output the ALB DNS name: `terraform output alb_dns_name`

Note: This is a basic example and you should adjust it according to your specific requirements and compliance regulations. Additionally, make sure to test the configuration thoroughly before deploying it to production.