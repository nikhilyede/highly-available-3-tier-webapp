variable "aws_region" {
  description = "AWS region for deploying the infrastructure"
  type        = string
  default     = "us-east-1"
}

variable "db_password" {
  description = "Master password for the RDS MySQL database"
  type        = string
  sensitive   = true
  nullable    = false
}

variable "db_snapshot_identifier" {
  description = "Optional RDS snapshot identifier used to restore the database. Leave null for a new database."
  type        = string
  default     = null
  nullable    = true
}



variable "final_snapshot_identifier" {
  description = "Optional RDS final snapshot identifier used when intentionally deleting the database. Leave null during normal operation."
  type        = string
  default     = null
  nullable    = true
}

variable "app_secret_key" {
  description = "Generated Flask session secret. Set by deploy.sh."
  type        = string
  sensitive   = true
  default     = null
  nullable    = true
}

variable "admin_username" {
  description = "Application administrator username. Set by deploy.sh."
  type        = string
  sensitive   = true
  default     = null
  nullable    = true
}

variable "admin_password_hash" {
  description = "Werkzeug password hash for the application administrator. Set by deploy.sh."
  type        = string
  sensitive   = true
  default     = null
  nullable    = true
}
