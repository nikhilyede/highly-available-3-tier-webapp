variable "project_name" {
  description = "Project name"
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "application_subnet_ids" {
  description = "Private application subnet IDs"
  type        = list(string)
}

variable "application_security_group_id" {
  description = "Application security group ID"
  type        = string
}

variable "common_tags" {
  description = "Common AWS tags"
  type        = map(string)
  default     = {}
}

variable "target_group_arns" {
  description = "ALB target group ARNs"
  type        = list(string)
  default     = []
}

variable "artifact_bucket_name" {
  type = string
}

variable "artifact_object_key" {
  type = string
}

variable "db_host" {
  type = string
}

variable "db_port" {
  type = number
}

variable "db_name" {
  type = string
}

variable "db_username" {
  type = string
}

variable "db_password_parameter_name" {
  type = string
}

variable "aws_region" {
  type = string
}
