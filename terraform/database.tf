# Employee database (REQ-NCA-P3-04): managed PostgreSQL outside the cluster,
# so the data survives a rebuild of the cluster or a redeploy of the application.

resource "aws_db_subnet_group" "hr" {
  name       = "${var.project}-data"
  subnet_ids = aws_subnet.data[*].id
  tags       = { Name = "${var.project}-data" }
}

resource "aws_db_instance" "hr" {
  identifier     = "${var.project}-hr"
  engine         = "postgres"
  engine_version = "16"
  instance_class = var.db_instance_class

  db_name  = "hr"
  username = "hr_admin"
  # RDS generates the password and keeps it in Secrets Manager. It never appears in Terraform or Git.
  manage_master_user_password = true

  allocated_storage     = 20
  max_allocated_storage = 50
  storage_type          = "gp2" # gp3 for RDS is blocked by a service control policy in the Fontys sandbox
  storage_encrypted     = true

  db_subnet_group_name   = aws_db_subnet_group.hr.name
  vpc_security_group_ids = [aws_security_group.database.id]
  publicly_accessible    = false
  multi_az               = false # single AZ to limit cost; see the design document for the failover trade-off

  backup_retention_period   = 7
  copy_tags_to_snapshot     = true
  deletion_protection       = false
  skip_final_snapshot       = false
  final_snapshot_identifier = "${var.project}-hr-final"

  auto_minor_version_upgrade = true
  apply_immediately          = true

  tags = { Name = "${var.project}-hr", CostCenter = "data" }
}
