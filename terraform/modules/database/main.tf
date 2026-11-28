# RDS DB Subnet Group
resource "aws_db_subnet_group" "main" {
  name       = "${var.project_name}-db-subnet-group"
  subnet_ids = var.database_subnet_ids

  tags = merge(var.common_tags, {
    Name = "${var.project_name}-db-subnet-group"
  })
}

# RDS MySQL Instance
resource "aws_db_instance" "main" {
  identifier = "${var.project_name}-mysql"

  engine         = "mysql"
  engine_version = "8.0"

  instance_class        = "db.t3.micro"
  allocated_storage     = 20
  max_allocated_storage = 50
  storage_type          = "gp3"
  storage_encrypted     = true

  # When restoring from a snapshot, the database name and credentials
  # are already contained in that snapshot.
  snapshot_identifier = var.snapshot_identifier

  db_name  = var.snapshot_identifier == null ? var.db_name : null
  username = var.snapshot_identifier == null ? var.db_username : null
  password = var.snapshot_identifier == null ? var.db_password : null

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [var.database_security_group_id]

  publicly_accessible = false
  multi_az            = false

  backup_retention_period    = 1
  auto_minor_version_upgrade = true

  # A final snapshot is created only when an identifier is supplied.
  skip_final_snapshot       = var.final_snapshot_identifier == null
  final_snapshot_identifier = var.final_snapshot_identifier

  deletion_protection = false

  tags = merge(var.common_tags, {
    Name = "${var.project_name}-mysql"
  })
}
