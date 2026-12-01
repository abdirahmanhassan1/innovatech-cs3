# Container platform: k3s (lightweight, CNCF-certified Kubernetes) on two EC2 nodes in two availability zones.

data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "random_password" "k3s_token" {
  length  = 48
  special = false
}

# The address is allocated before the server exists, so it can be put in the API server certificate (--tls-san).
resource "aws_eip" "k3s" {
  domain = "vpc"
  tags   = { Name = "${var.project}-k3s-eip" }
}

locals {
  server_ip   = cidrhost(local.cluster_cidrs[0], 10) # 10.30.0.10
  agent_ip    = cidrhost(local.cluster_cidrs[1], 10) # 10.30.1.10
  portal_host = "hr.${replace(aws_eip.k3s.public_ip, ".", "-")}.sslip.io"
  portal_url  = "https://${local.portal_host}"
}

# ---------- Node role: what the pods on the nodes may do in AWS ----------

resource "aws_iam_role" "node" {
  name = "${var.project}-node"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "node" {
  name = "hr-portal"
  role = aws_iam_role.node.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "StartAndReadLifecycleWorkflows"
        Effect   = "Allow"
        Action   = ["states:StartExecution"]
        Resource = [aws_sfn_state_machine.onboarding.arn, aws_sfn_state_machine.offboarding.arn]
      },
      {
        Sid      = "ReadWorkflowResults"
        Effect   = "Allow"
        Action   = ["states:DescribeExecution"]
        Resource = ["arn:aws:states:${var.region}:${data.aws_caller_identity.current.account_id}:execution:${var.project}-*"]
      },
      {
        Sid      = "ReadDatabaseCredentials"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = [aws_db_instance.hr.master_user_secret[0].secret_arn]
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "node_ssm" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "node" {
  name = "${var.project}-node"
  role = aws_iam_role.node.name
}

data "aws_caller_identity" "current" {}

# ---------- Nodes ----------

resource "aws_instance" "server" {
  ami                    = data.aws_ssm_parameter.ubuntu.value
  instance_type          = var.server_instance_type
  subnet_id              = aws_subnet.cluster[0].id
  private_ip             = local.server_ip
  vpc_security_group_ids = [aws_security_group.cluster.id]
  key_name               = var.key_name
  iam_instance_profile   = aws_iam_instance_profile.node.name

  # Hop limit 2: pods run one network hop further than the node and need the instance metadata for AWS credentials.
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted   = true
  }

  user_data = templatefile("${path.module}/templates/k3s-server.sh.tftpl", {
    token     = random_password.k3s_token.result
    public_ip = aws_eip.k3s.public_ip
    zone      = var.azs[0]
  })

  # A new Ubuntu image must not replace a running node; updates are installed in place.
  lifecycle {
    ignore_changes = [ami, user_data]
  }

  tags = { Name = "k3s-server", Role = "k3s-server", CostCenter = "platform" }
}

resource "aws_eip_association" "k3s" {
  instance_id   = aws_instance.server.id
  allocation_id = aws_eip.k3s.id
}

resource "aws_instance" "agent" {
  ami                    = data.aws_ssm_parameter.ubuntu.value
  instance_type          = var.agent_instance_type
  subnet_id              = aws_subnet.cluster[1].id
  private_ip             = local.agent_ip
  vpc_security_group_ids = [aws_security_group.cluster.id]
  key_name               = var.key_name
  iam_instance_profile   = aws_iam_instance_profile.node.name

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted   = true
  }

  user_data = templatefile("${path.module}/templates/k3s-agent.sh.tftpl", {
    token     = random_password.k3s_token.result
    server_ip = local.server_ip
    zone      = var.azs[1]
  })

  lifecycle {
    ignore_changes = [ami, user_data]
  }

  tags = { Name = "k3s-agent", Role = "k3s-agent", CostCenter = "platform" }
}
