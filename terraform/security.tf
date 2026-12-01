# Least-privilege firewall rules (REQ-NCA-P3-07). Every rule names its source; nothing is open "just in case".

resource "aws_security_group" "cluster" {
  name        = "${var.project}-cluster-sg"
  description = "k3s nodes: HTTP/HTTPS from the internet, SSH and Kubernetes API from the admin only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-cluster-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "cluster_http" {
  security_group_id = aws_security_group.cluster.id
  description       = "HTTP, only used for the Let's Encrypt challenge and the redirect to HTTPS"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

resource "aws_vpc_security_group_ingress_rule" "cluster_https" {
  security_group_id = aws_security_group.cluster.id
  description       = "HTTPS to the HR portal through the Traefik ingress"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_ingress_rule" "cluster_ssh" {
  security_group_id = aws_security_group.cluster.id
  description       = "SSH from the admin laptop"
  cidr_ipv4         = var.admin_cidr
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
}

resource "aws_vpc_security_group_ingress_rule" "cluster_kubeapi" {
  security_group_id = aws_security_group.cluster.id
  description       = "Kubernetes API (kubectl) from the admin laptop"
  cidr_ipv4         = var.admin_cidr
  ip_protocol       = "tcp"
  from_port         = 6443
  to_port           = 6443
}

resource "aws_vpc_security_group_ingress_rule" "cluster_nodes" {
  security_group_id            = aws_security_group.cluster.id
  description                  = "Node-to-node traffic inside the cluster (k3s API, flannel VXLAN, kubelet)"
  referenced_security_group_id = aws_security_group.cluster.id
  ip_protocol                  = "-1"
}

resource "aws_vpc_security_group_egress_rule" "cluster_out" {
  security_group_id = aws_security_group.cluster.id
  description       = "Outbound: container images, AWS APIs, package updates"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_security_group" "database" {
  name        = "${var.project}-db-sg"
  description = "RDS PostgreSQL: only from the k3s nodes"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-db-sg" }
}

resource "aws_vpc_security_group_ingress_rule" "db_from_cluster" {
  security_group_id            = aws_security_group.database.id
  description                  = "PostgreSQL from the cluster nodes (the API pods)"
  referenced_security_group_id = aws_security_group.cluster.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_security_group" "workplace" {
  name        = "${var.project}-workplace-sg"
  description = "Employee workplaces: no inbound traffic, access only through AWS Systems Manager"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${var.project}-workplace-sg" }
}

resource "aws_vpc_security_group_egress_rule" "workplace_https" {
  security_group_id = aws_security_group.workplace.id
  description       = "HTTPS: Systems Manager, package repositories, snap store"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "workplace_http" {
  security_group_id = aws_security_group.workplace.id
  description       = "HTTP: Ubuntu package mirrors"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}
