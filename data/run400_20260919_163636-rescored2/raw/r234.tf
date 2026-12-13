**Terraform Configuration: VPC with EC2 Instance, EBS Volume, and IAM Instance Profile**
====================================================================================

### Overview

This Terraform configuration creates a VPC, runs an EC2 instance with an attached EBS volume, and applies an IAM instance profile. It follows general infrastructure best practices, including consistent resource naming, descriptive tags for cost allocation and ownership, parameterization of the volume size, and exposure of the instance ID as an output.

### Variables

```terraform
# File: variables.tf

variable "volume_size" {
  type        = number
  description = "The size of the EBS volume (in GB)"
}

variable "instance_type" {
  type        = string
  description = "The type of EC2 instance"
  default     = "t2.micro"
}

variable "ami_id" {
  type        = string
  description = "The ID of the Amazon Machine Image"
}

variable "iam_instance_profile_name" {
  type        = string
  description = "The name of the IAM instance profile"
}
```

### Resources

```terraform
# File: main.tf

provider "aws" {
  region = "us-west-2"
}

# Create a VPC
resource "aws_vpc" "example_vpc" {
  cidr_block = "10.0.0.0/16"
  tags = {
    Name        = "example-vpc"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Create a subnet
resource "aws_subnet" "example_subnet" {
  vpc_id            = aws_vpc.example_vpc.id
  cidr_block        = "10.0.1.0/24"
  availability_zone = "us-west-2a"
  tags = {
    Name        = "example-subnet"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Create an IAM instance profile
data "aws_iam_instance_profile" "example_profile" {
  name = var.iam_instance_profile_name
}

# Create an EBS volume
resource "aws_ebs_volume" "example_volume" {
  size           = var.volume_size
  availability_zone = "us-west-2a"
  tags = {
    Name        = "example-volume"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Create an EC2 instance
resource "aws_instance" "example_instance" {
  ami           = var.ami_id
  instance_type = var.instance_type
  subnet_id     = aws_subnet.example_subnet.id
  iam_instance_profile {
    arn = data.aws_iam_instance_profile.example_profile.arn
  }
  tags = {
    Name        = "example-instance"
    Environment = "dev"
    Owner       = "your-name"
  }
}

# Attach the EBS volume to the EC2 instance
resource "aws_volume_attachment" "example_attachment" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.example_volume.id
  instance_id = aws_instance.example_instance.id
}
```

### Outputs

```terraform
# File: outputs.tf

output "instance_id" {
  value       = aws_instance.example_instance.id
  description = "The ID of the EC2 instance"
}
```

### Example Usage

```terraform
# File: terraform.tfvars

volume_size           = 30
ami_id                = "ami-0c94855ba95c71c99"
iam_instance_profile_name = "example-profile"
```

To apply this configuration, run the following commands:

```bash
terraform init
terraform apply
```

This will create a VPC, subnet, EBS volume, EC2 instance, and attach the EBS volume to the EC2 instance. The instance ID will be exposed as an output. Make sure to replace the `ami_id` and `iam_instance_profile_name` variables with your own values.