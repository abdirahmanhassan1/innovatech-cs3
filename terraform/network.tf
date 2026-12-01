# Network segmentation: one VPC with three tiers.
#   cluster   - public subnets for the k3s nodes (ingress from the internet on 80/443 only)
#   workplace - employee workplaces: outbound only, no inbound traffic at all
#   data      - private subnets for RDS, no route to the internet

locals {
  cluster_cidrs   = [cidrsubnet(var.vpc_cidr, 8, 0), cidrsubnet(var.vpc_cidr, 8, 1)]   # 10.30.0.0/24, 10.30.1.0/24
  workplace_cidrs = [cidrsubnet(var.vpc_cidr, 8, 20)]                                  # 10.30.20.0/24
  data_cidrs      = [cidrsubnet(var.vpc_cidr, 8, 10), cidrsubnet(var.vpc_cidr, 8, 11)] # 10.30.10.0/24, 10.30.11.0/24
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.project}-vpc" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project}-igw" }
}

resource "aws_subnet" "cluster" {
  count                   = 2
  vpc_id                  = aws_vpc.main.id
  cidr_block              = local.cluster_cidrs[count.index]
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = true
  tags                    = { Name = "${var.project}-cluster-${count.index}", Tier = "cluster" }
}

resource "aws_subnet" "workplace" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = local.workplace_cidrs[0]
  availability_zone       = var.azs[0]
  map_public_ip_on_launch = true # outbound internet for updates and SSM; the security group allows no inbound traffic
  tags                    = { Name = "${var.project}-workplace", Tier = "workplace" }
}

resource "aws_subnet" "data" {
  count             = 2
  vpc_id            = aws_vpc.main.id
  cidr_block        = local.data_cidrs[count.index]
  availability_zone = var.azs[count.index]
  tags              = { Name = "${var.project}-data-${count.index}", Tier = "data" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = { Name = "${var.project}-public" }
}

# The data subnets get their own route table without a default route: RDS cannot reach the internet.
resource "aws_route_table" "data" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project}-data" }
}

resource "aws_route_table_association" "cluster" {
  count          = 2
  subnet_id      = aws_subnet.cluster[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "workplace" {
  subnet_id      = aws_subnet.workplace.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "data" {
  count          = 2
  subnet_id      = aws_subnet.data[count.index].id
  route_table_id = aws_route_table.data.id
}
