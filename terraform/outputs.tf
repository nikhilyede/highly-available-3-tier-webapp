
output "application_url" {
  description = "Public URL of the application"
  value       = "http://${module.alb.alb_dns_name}"
}

output "load_balancer_dns" {
  description = "Application Load Balancer DNS name"
  value       = module.alb.alb_dns_name
}

output "database_endpoint" {
  description = "RDS MySQL endpoint"
  value       = module.database.db_endpoint
}

output "database_name" {
  description = "Application database name"
  value       = module.database.db_name
}

output "autoscaling_group_name" {
  description = "EC2 Auto Scaling Group name"
  value       = module.compute.autoscaling_group_name
}

output "vpc_id" {
  description = "Application VPC ID"
  value       = module.vpc.vpc_id
}
