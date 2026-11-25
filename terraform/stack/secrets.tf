# Three secrets reach the task, all through ECS `secrets` (never plain env):
#   - the RDS master user, created and rotated by RDS itself
#   - the Frappe Administrator password, generated here
#   - the Datadog API key, created outside Terraform (see variables.tf)

resource "random_password" "admin" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "admin_password" {
  name                    = "${var.name}/admin-password"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "admin_password" {
  secret_id     = aws_secretsmanager_secret.admin_password.id
  secret_string = random_password.admin.result
}

locals {
  db_master_secret_arn = aws_db_instance.this.master_user_secret[0].secret_arn
}
