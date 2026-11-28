variable "project_name" {
  description = "Project name"
  type        = string
}

variable "database_subnet_ids" {
  description = "Private database subnet IDs"
  type        = list(string)
}

variable "database_security_group_id" {
  description = "Database security group ID"
  type        = string
}

variable "db_name" {
  description = "Initial database name"
  type        = string
  default     = "cloud_tasks"
}

variable "db_username" {
  description = "Database master username"
  type        = string
  default     = "webappadmin"
}

variable "db_password" {
  description = "Database master password"
  type        = string
  sensitive   = true
}

variable "common_tags" {
  description = "Common AWS resource tags"
  type        = map(string)
  default     = {}
}

variable "snapshot_identifier" {
  description = "Optional existing RDS snapshot identifier for database restoration."
  type        = string
  default     = null
  nullable    = true
}


variable "final_snapshot_identifier" {
  description = "Optional final snapshot identifier for RDS deletion."
  type        = string
  default     = null
  nullable    = true
}
