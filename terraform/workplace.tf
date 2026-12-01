# Digital workplaces: one launch template per role. The onboarding workflow starts an instance from the template
# that matches the employee's role, so each role gets exactly its own applications (REQ-NCA-P3-03).
# Every workplace registers with AWS Systems Manager at boot (enrollment) and applies the security baseline
# before the applications are installed (REQ-NCA-P3-02).

resource "aws_iam_role" "workplace" {
  name = "${var.project}-workplace"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

# Only what Systems Manager needs to manage the device; no other AWS access.
resource "aws_iam_role_policy_attachment" "workplace_ssm" {
  role       = aws_iam_role.workplace.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "workplace" {
  name = "${var.project}-workplace"
  role = aws_iam_role.workplace.name
}

resource "aws_launch_template" "workplace" {
  for_each = var.workplace_roles

  name          = "${var.project}-workplace-${each.key}"
  image_id      = data.aws_ssm_parameter.ubuntu.value
  instance_type = var.workplace_instance_type

  iam_instance_profile {
    name = aws_iam_instance_profile.workplace.name
  }

  network_interfaces {
    subnet_id                   = aws_subnet.workplace.id
    security_groups             = [aws_security_group.workplace.id]
    associate_public_ip_address = true
  }

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size = 12
      volume_type = "gp3"
      encrypted   = true
    }
  }

  user_data = base64encode(templatefile("${path.module}/templates/workplace.sh.tftpl", {
    role = each.key
    apps = join(" ", each.value)
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = { Project = var.project, Role = each.key, CostCenter = "workplace", ManagedBy = "onboarding-workflow" }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Project = var.project, Role = each.key, CostCenter = "workplace" }
  }
}
