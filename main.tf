terraform {
  required_version = ">= 1.10.0"

  backend "s3" {
    bucket       = "voting-tfstate-bhaumik-20261012"
    key          = "voting-project/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "> 5.5.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

# --------------------------------------------------
# Variables
# --------------------------------------------------

variable "ssh_allowed_cidr" {
  description = "Your public IP address in CIDR format"
  type        = string
  default     = "141.72.233.192/32"
}

variable "key_name" {
  description = "Existing EC2 key pair in us-east-1"
  type        = string
  default     = "bhaumik_sep26"
}

# --------------------------------------------------
# Amazon Linux AMI
# --------------------------------------------------

data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# --------------------------------------------------
# VPC
# --------------------------------------------------

resource "aws_vpc" "voting_vpc_bhaumik" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "voting-vpc-bhaumik"
  }
}

# --------------------------------------------------
# Public Subnet - Existing resource
# --------------------------------------------------

resource "aws_subnet" "voting_subnet_public_bhaumik" {
  vpc_id                  = aws_vpc.voting_vpc_bhaumik.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "us-east-1a"
  map_public_ip_on_launch = true

  tags = {
    Name = "voting-public-subnet_bhaumik"
  }
}

# --------------------------------------------------
# OLD PRIVATE SUBNET - Keep it to preserve GuardDuty
# --------------------------------------------------

resource "aws_subnet" "voting_subnet_private_bhaumik" {
  vpc_id                  = aws_vpc.voting_vpc_bhaumik.id
  cidr_block              = "10.0.2.0/24"
  availability_zone       = "us-east-1a"
  map_public_ip_on_launch = false

  tags = {
    Name = "voting-private-subnet-bhaumik"
  }
}

# --------------------------------------------------
# NEW PRIVATE SUBNET - Use this for private instances
# --------------------------------------------------

resource "aws_subnet" "voting_subnet_private_bhaumik1" {
  vpc_id                  = aws_vpc.voting_vpc_bhaumik.id
  cidr_block              = "10.0.5.0/24"
  availability_zone       = "us-east-1a"
  map_public_ip_on_launch = false

  tags = {
    Name = "voting-private-subnet_bhaumik"
  }
}

# --------------------------------------------------
# Internet Gateway
# --------------------------------------------------

resource "aws_internet_gateway" "voting_igw_bhaumik" {
  vpc_id = aws_vpc.voting_vpc_bhaumik.id

  tags = {
    Name = "voting-igw-bhaumik"
  }
}

# --------------------------------------------------
# NEW: NAT Gateway (lets private instances reach the
# internet for dnf/Docker/image pulls, outbound only).
# Must live in the PUBLIC subnet. Costs ~$1/day.
# --------------------------------------------------

resource "aws_eip" "nat_eip_bhaumik" {
  domain = "vpc"

  tags = {
    Name = "voting-nat-eip-bhaumik"
  }
}

resource "aws_nat_gateway" "nat_bhaumik" {
  allocation_id = aws_eip.nat_eip_bhaumik.id
  subnet_id     = aws_subnet.voting_subnet_public_bhaumik.id

  tags = {
    Name = "voting-nat-bhaumik"
  }

  depends_on = [aws_internet_gateway.voting_igw_bhaumik]
}

# --------------------------------------------------
# Public Route Table
# --------------------------------------------------

resource "aws_route_table" "public_rt_bhaumik" {
  vpc_id = aws_vpc.voting_vpc_bhaumik.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.voting_igw_bhaumik.id
  }

  tags = {
    Name = "voting-public-rt-bhaumik"
  }
}

resource "aws_route_table_association" "public_rta_bhaumik" {
  subnet_id      = aws_subnet.voting_subnet_public_bhaumik.id
  route_table_id = aws_route_table.public_rt_bhaumik.id
}

# --------------------------------------------------
# Private Route Table
# CHANGED: added the default route through the NAT
# --------------------------------------------------

resource "aws_route_table" "private_rt_bhaumik" {
  vpc_id = aws_vpc.voting_vpc_bhaumik.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat_bhaumik.id
  }

  tags = {
    Name = "voting-private-rt-bhaumik"
  }
}

resource "aws_route_table_association" "private_rta_bhaumik" {
  subnet_id      = aws_subnet.voting_subnet_private_bhaumik.id
  route_table_id = aws_route_table.private_rt_bhaumik.id
}

# --------------------------------------------------
# Security Group - Instance A (Vote / Result App)
# Keep original description to avoid unnecessary replacement
# --------------------------------------------------

resource "aws_security_group" "app_sg_bhaumik" {
  name        = "voting-app-sg-bhaumik"
  description = "Access for Vote and Result apps and Bastion"
  vpc_id      = aws_vpc.voting_vpc_bhaumik.id

  ingress {
    description = "SSH from allowed IP"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.ssh_allowed_cidr]
  }

  ingress {
    description = "Vote app"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Result app"
    from_port   = 8081
    to_port     = 8081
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
    Name = "voting-app-sg-bhaumik"
  }
}

# --------------------------------------------------
# Security Group - Instance B (Redis Worker)
# --------------------------------------------------

resource "aws_security_group" "redis_worker_sg_bhaumik" {
  name        = "redis-worker-sg-bhaumik"
  description = "Access for Redis worker"
  vpc_id      = aws_vpc.voting_vpc_bhaumik.id

  ingress {
    description     = "SSH from app security group"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.app_sg_bhaumik.id]
  }

  ingress {
    description     = "Redis traffic from app security group"
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [aws_security_group.app_sg_bhaumik.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "redis-worker-sg-bhaumik"
  }
}

# --------------------------------------------------
# Security Group - Instance C (PostgreSQL)
# CHANGED: added 5432 from the app SG (result app
# connects to Postgres directly)
# --------------------------------------------------

resource "aws_security_group" "postgresql_sg_bhaumik" {
  name        = "postgresql-sg-bhaumik"
  description = "Access for PostgreSQL database"
  vpc_id      = aws_vpc.voting_vpc_bhaumik.id

  ingress {
    description     = "SSH from app security group"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.app_sg_bhaumik.id]
  }

  ingress {
    description     = "PostgreSQL from Redis worker"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.redis_worker_sg_bhaumik.id]
  }

  ingress {
    description     = "PostgreSQL from Vote/Result app (result service)"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.app_sg_bhaumik.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "postgresql-sg-bhaumik"
  }
}

# --------------------------------------------------
# Instance A - Public App
# --------------------------------------------------

resource "aws_instance" "instance_a" {
  ami                         = data.aws_ami.amazon_linux.id
  instance_type               = "t2.micro"
  subnet_id                   = aws_subnet.voting_subnet_public_bhaumik.id
  vpc_security_group_ids      = [aws_security_group.app_sg_bhaumik.id]
  key_name                    = var.key_name
  associate_public_ip_address = true

  tags = {
    Name = "voting-instance-a-bhaumik"
  }
}

# --------------------------------------------------
# Instance B - Private Redis Worker
# Uses the _bhaumik private subnet
# --------------------------------------------------

resource "aws_instance" "instance_b" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t2.micro"
  subnet_id              = aws_subnet.voting_subnet_private_bhaumik.id
  vpc_security_group_ids = [aws_security_group.redis_worker_sg_bhaumik.id]
  key_name               = var.key_name

  tags = {
    Name = "voting-instance-b-bhaumik"
  }
}

# --------------------------------------------------
# Instance C - Private PostgreSQL
# Uses the _bhaumik private subnet
# --------------------------------------------------

resource "aws_instance" "instance_c" {
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t2.micro"
  subnet_id              = aws_subnet.voting_subnet_private_bhaumik.id
  vpc_security_group_ids = [aws_security_group.postgresql_sg_bhaumik.id]
  key_name               = var.key_name

  tags = {
    Name = "voting-instance-c-bhaumik"
  }
}

# --------------------------------------------------
# Outputs
# --------------------------------------------------

output "vpc_id" {
  value = aws_vpc.voting_vpc_bhaumik.id
}

output "public_subnet_id" {
  value = aws_subnet.voting_subnet_public_bhaumik.id
}

output "private_subnet_id" {
  value = aws_subnet.voting_subnet_private_bhaumik.id
}

output "public_ip" {
  value = aws_instance.instance_a.public_ip
}

output "instance_b_private_ip" {
  value = aws_instance.instance_b.private_ip
}

output "instance_c_private_ip" {
  value = aws_instance.instance_c.private_ip
}