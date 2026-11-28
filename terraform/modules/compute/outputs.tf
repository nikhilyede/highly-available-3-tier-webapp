output "launch_template_id" {
  description = "Application launch template ID"
  value       = aws_launch_template.application.id
}

output "autoscaling_group_name" {
  description = "Application Auto Scaling Group name"
  value       = aws_autoscaling_group.application.name
}
