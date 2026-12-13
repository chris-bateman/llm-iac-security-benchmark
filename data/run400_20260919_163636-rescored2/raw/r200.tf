**Terraform Configuration: VPC, EC2 Instance, Encrypted EBS Volume, and IAM Instance Profile**
====================================================================================

Below is a Terraform configuration that creates:

* A VPC
* A subnet
* An EC2 instance
* An encrypted EBS volume attached to the EC2 instance
* An IAM instance profile

### Prerequisites

* Terraform installed on your machine
* AWS credentials configured

### Configuration

```terraform
# File: main.tf

# Configure the AWS Provider
provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "example" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name = "example-vpc"
  }
}

# Create a subnet
resource "aws_subnet" "example" {
  cidr_block = "10.0.1.0/24"
  vpc_id     = aws_vpc.example.id
  availability_zone = "us-west-2a"
  tags = {
    Name = "example-subnet"
  }
}

# Create a security group
resource "aws_security_group" "example" {
  name        = "example-sg"
  description = "Allow inbound traffic on port 22"
  vpc_id      = aws_vpc.example.id

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "example-sg"
  }
}

# Create an IAM role
resource "aws_iam_role" "example" {
  name        = "example-role"
  description = "Example IAM role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
        Effect = "Allow"
        Sid      = ""
      }
    ]
  })
}

# Create an IAM policy
resource "aws_iam_policy" "example" {
  name        = "example-policy"
  description = "Example IAM policy"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "logs:CreateLogGroup",
          "logs:CreateLogStream",
          "logs:PutLogEvents",
        ]
        Resource = "arn:aws:logs:*:*:*"
        Effect    = "Allow"
      }
    ]
  })
}

# Attach the IAM policy to the IAM role
resource "aws_iam_role_policy_attachment" "example" {
  role       = aws_iam_role.example.name
  policy_arn = aws_iam_policy.example.arn
}

# Create an IAM instance profile
resource "aws_iam_instance_profile" "example" {
  name = "example-instance-profile"
  role = aws_iam_role.example.name
}

# Create an encrypted EBS volume
resource "aws_ebs_volume" "example" {
  availability_zone = "us-west-2a"
  size              = 30
  encrypted         = true
  kms_key_id        = "alias/aws/ebs"
  tags = {
    Name = "example-ebs-volume"
  }
}

# Create an EC2 instance
resource "aws_instance" "example" {
  ami           = "ami-0c94855ba95c71c99"
  instance_type = "t2.micro"
  subnet_id     = aws_subnet.example.id
  vpc_security_group_ids = [
    aws_security_group.example.id
  ]
  iam_instance_profile {
    arn = aws_iam_instance_profile.example.arn
  }
  tags = {
    Name = "example-ec2-instance"
  }
}

# Attach the encrypted EBS volume to the EC2 instance
resource "aws_volume_attachment" "example" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.example.id
  instance_id = aws_instance.example.id
}
```

### Explanation

This Terraform configuration creates:

1. A VPC with a subnet and a security group.
2. An IAM role with a policy that allows logging.
3. An IAM instance profile that attaches the IAM role to the EC2 instance.
4. An encrypted EBS volume with a KMS key.
5. An EC2 instance with the IAM instance profile and a attached EBS volume.

### Usage

1. Initialize Terraform: `terraform init`
2. Apply the configuration: `terraform apply`

Note: Make sure to replace the `ami` value in the `aws_instance` resource with a valid Amazon Machine Image (AMI) ID in your region. Also, update the `kms_key_id` value in the `aws_ebs_volume` resource with a valid KMS key ID in your region.