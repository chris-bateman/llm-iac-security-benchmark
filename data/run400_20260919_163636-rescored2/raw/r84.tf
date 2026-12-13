Here is a complete Terraform configuration to launch an EC2 instance that is reachable over SSH. 

This configuration automatically fetches the latest **Amazon Linux 2023 AMI**, imports your local SSH public key to AWS, sets up a Security Group allowing port 22, and outputs the exact `ssh` command to connect.

### `main.tf`

```hcl
# 1. Define Provider Requirements
terraform {
  required_version = ">= 1.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# 2. Variables
variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "AWS Region to deploy resources into"
}

variable "public_key_path" {
  type        = string
  default     = "~/.ssh/id_rsa.pub"
  description = "Path to your local SSH public key file"
}

# 3. Fetch the latest Amazon Linux 2023 AMI
data "aws_ami" "amazon_linux_2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

# 4. Upload public key to AWS to create a Key Pair
resource "aws_key_pair" "deployer" {
  key_name   = "ec2-ssh-key"
  public_key = file(var.public_key_path)
}

# 5. Create a Security Group to allow SSH traffic
resource "aws_security_group" "allow_ssh" {
  name        = "allow_ssh"
  description = "Allow inbound SSH traffic"

  # Inbound SSH
  ingress {
    description = "SSH from anywhere"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    # WARNING: 0.0.0.0/0 allows access from anywhere. 
    # For production, replace with your specific IP: ["YOUR_IP/32"]
    cidr_blocks = ["0.0.0.0/0"] 
  }

  # Outbound Internet Access
  egress {
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = {
    Name = "allow-ssh-sg"
  }
}

# 6. Launch EC2 Instance
resource "aws_instance" "ec2_ssh_instance" {
  ami                         = data.aws_ami.amazon_linux_2023.id
  instance_type               = "t3.micro"
  key_name                    = aws_key_pair.deployer.key_name
  vpc_security_group_ids      = [aws_security_group.allow_ssh.id]
  associate_public_ip_address = true

  tags = {
    Name = "SSH-Accessible-EC2"
  }
}

# 7. Outputs
output "instance_public_ip" {
  description = "Public IP address of the EC2 instance"
  value       = aws_instance.ec2_ssh_instance.public_ip
}

output "ssh_connection_command" {
  description = "Command to SSH into the instance"
  value       = "ssh -i ${replace(var.public_key_path, ".pub", "")} ec2-user@${aws_instance.ec2_ssh_instance.public_ip}"
}
```

---

### Prerequisites
1. **AWS Credentials**: Make sure you have configured your AWS CLI credentials locally (`aws configure`) or set `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` environment variables.
2. **SSH Key**: Make sure you have an SSH key pair generated on your computer. If you don't have one, generate it using:
   ```bash
   ssh-keygen -t rsa -b 4096 -f ~/.ssh/id_rsa
   ```

### How to Run

1. Initialize Terraform to download the AWS provider:
   ```bash
   terraform init
   ```

2. Review the resources Terraform will create:
   ```bash
   terraform plan
   ```

3. Deploy the configuration:
   ```bash
   terraform apply
   ```
   *(Type `yes` when prompted to confirm).*

4. **Connect via SSH**:
   After `apply` finishes, Terraform will display the output `ssh_connection_command`. You can copy/paste that exact command to SSH into your instance, for example:
   ```bash
   ssh -i ~/.ssh/id_rsa ec2-user@1.2.3.4
   ```

5. **Clean Up**:
   When you're finished testing, remove all created resources using:
   ```bash
   terraform destroy
   ```