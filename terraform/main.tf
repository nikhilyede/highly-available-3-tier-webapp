locals {
  project_name = "ha-3tier-webapp"

  common_tags = {
    Project     = "Highly-Available-3-Tier-WebApp"
    Environment = "Development"
    ManagedBy   = "Terraform"
  }

  artifact_bucket_name = "${local.project_name}-${data.aws_caller_identity.current.account_id}-${var.aws_region}"
}

data "aws_caller_identity" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

# Private S3 bucket for the Flask application package
resource "aws_s3_bucket" "application" {
  bucket = local.artifact_bucket_name
  tags   = local.common_tags
}

resource "aws_s3_bucket_public_access_block" "application" {
  bucket                  = aws_s3_bucket.application.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "application" {
  bucket = aws_s3_bucket.application.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_object" "application" {
  bucket      = aws_s3_bucket.application.id
  key         = "application.zip"
  source      = "${path.root}/../application.zip"
  source_hash = filemd5("${path.root}/../application.zip")
}

# Database password encrypted in AWS Systems Manager Parameter Store
resource "aws_ssm_parameter" "db_password" {
  name        = "/${local.project_name}/database/password"
  description = "Database password for the application"
  type        = "SecureString"
  value       = var.db_password
  tags        = local.common_tags
}

# Application authentication secrets encrypted in Systems Manager.
resource "aws_ssm_parameter" "app_secret_key" {
  name        = "/${local.project_name}/app/secret-key"
  description = "Flask application session secret"
  type        = "SecureString"
  value       = coalesce(var.app_secret_key, "UNCONFIGURED")
  tags        = local.common_tags
}

resource "aws_ssm_parameter" "admin_username" {
  name        = "/${local.project_name}/app/admin-username"
  description = "Application administrator username"
  type        = "SecureString"
  value       = coalesce(var.admin_username, "UNCONFIGURED")
  tags        = local.common_tags
}

resource "aws_ssm_parameter" "admin_password_hash" {
  name        = "/${local.project_name}/app/admin-password-hash"
  description = "Werkzeug hash of the application administrator password"
  type        = "SecureString"
  value       = coalesce(var.admin_password_hash, "UNCONFIGURED")
  tags        = local.common_tags
}

module "vpc" {
  source = "./modules/vpc"

  project_name       = local.project_name
  availability_zones = slice(data.aws_availability_zones.available.names, 0, 2)
  common_tags        = local.common_tags
}

module "security" {
  source = "./modules/security"

  project_name = local.project_name
  vpc_id       = module.vpc.vpc_id
  common_tags  = local.common_tags
}

module "alb" {
  source = "./modules/alb"

  project_name          = local.project_name
  vpc_id                = module.vpc.vpc_id
  public_subnet_ids     = module.vpc.public_subnet_ids
  alb_security_group_id = module.security.alb_security_group_id
  common_tags           = local.common_tags
}

module "database" {
  source = "./modules/database"

  project_name               = local.project_name
  database_subnet_ids        = module.vpc.database_subnet_ids
  database_security_group_id = module.security.database_security_group_id

  db_name                   = "cloud_tasks"
  db_username               = "webappadmin"
  db_password               = var.db_password
  snapshot_identifier       = var.db_snapshot_identifier
  final_snapshot_identifier = var.final_snapshot_identifier

  common_tags = local.common_tags
}

module "compute" {
  source = "./modules/compute"

  project_name                  = local.project_name
  application_subnet_ids        = module.vpc.application_subnet_ids
  application_security_group_id = module.security.application_security_group_id

  instance_type     = "t3.micro"
  target_group_arns = [module.alb.target_group_arn]

  artifact_bucket_name = aws_s3_bucket.application.bucket
  artifact_object_key  = aws_s3_object.application.key

  db_host                    = module.database.db_address
  db_port                    = module.database.db_port
  db_name                    = module.database.db_name
  db_username                = "webappadmin"
  db_password_parameter_name = aws_ssm_parameter.db_password.name
  aws_region                 = var.aws_region

  common_tags = local.common_tags

  depends_on = [
    aws_s3_object.application,
    aws_ssm_parameter.db_password,
    aws_ssm_parameter.app_secret_key,
    aws_ssm_parameter.admin_username,
    aws_ssm_parameter.admin_password_hash
  ]
}
