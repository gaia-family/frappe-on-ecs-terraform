output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "dns_record" {
  description = "The record site_name needs. Null when Terraform manages it in Route53."
  value = local.manage_dns ? null : {
    name  = var.site_name
    type  = "CNAME"
    value = aws_lb.this.dns_name
  }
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
