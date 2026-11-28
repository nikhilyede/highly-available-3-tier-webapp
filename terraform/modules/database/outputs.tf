output "db_endpoint" {
  description = "RDS MySQL endpoint"
  value       = aws_db_instance.main.endpoint
}

output "db_address" {
  description = "RDS MySQL hostname"
  value       = aws_db_instance.main.address
}

output "db_port" {
  description = "RDS MySQL port"
  value       = aws_db_instance.main.port
}

output "db_name" {
  description = "Database name"
  value       = aws_db_instance.main.db_name
}
