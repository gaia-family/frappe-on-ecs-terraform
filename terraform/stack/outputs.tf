output "alb_dns_name" {
  description = "Point a CNAME for site_name at this."
  value       = aws_lb.this.dns_name
}

output "cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "service_name" {
  value = aws_ecs_service.frappe.name
}

output "task_definition_arn" {
  value = aws_ecs_task_definition.frappe.arn
}

output "admin_password_secret_arn" {
  value = aws_secretsmanager_secret.admin_password.arn
}
