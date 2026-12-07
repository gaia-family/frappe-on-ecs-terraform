# Runs with `terraform test`. The AWS provider is mocked, so this needs no
# credentials and creates nothing: it checks which resources the
# configuration asks for under each set of inputs.

mock_provider "aws" {
  # Provider-side validation still runs on mocked values, so policies must be real JSON.
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.0.0.0/16" }
  }

  mock_resource "aws_db_instance" {
    defaults = {
      address = "frappe-poc.abc.us-east-1.rds.amazonaws.com"
      port    = 3306
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:us-east-1:111111111111:secret:rds-master"
        kms_key_id    = ""
        secret_status = "active"
      }]
    }
  }

  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:111111111111:certificate/created"
      domain_validation_options = [{
        domain_name           = "erp.example.com"
        resource_record_name  = "_abc.erp.example.com."
        resource_record_type  = "CNAME"
        resource_record_value = "_def.acm-validations.aws."
      }]
    }
  }

  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/created" }
  }

  mock_resource "aws_lb" {
    defaults = {
      arn      = "arn:aws:elasticloadbalancing:us-east-1:111111111111:loadbalancer/app/frappe-poc/1"
      dns_name = "internal-frappe-poc-123.us-east-1.elb.amazonaws.com"
      zone_id  = "Z35SXDOTRQ7X7K"
    }
  }

  # Attributes other resources validate as ARNs.
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/frappe-poc-role" }
  }

  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-1:111111111111:targetgroup/frappe-poc/1" }
  }

  mock_resource "aws_ecs_cluster" {
    defaults = {
      id  = "arn:aws:ecs:us-east-1:111111111111:cluster/frappe-poc"
      arn = "arn:aws:ecs:us-east-1:111111111111:cluster/frappe-poc"
    }
  }

  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-east-1:111111111111:task-definition/frappe-poc:1" }
  }

  mock_resource "aws_efs_file_system" {
    defaults = { arn = "arn:aws:elasticfilesystem:us-east-1:111111111111:file-system/fs-1" }
  }

  mock_resource "aws_efs_access_point" {
    defaults = { arn = "arn:aws:elasticfilesystem:us-east-1:111111111111:access-point/fsap-1" }
  }

  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-east-1:111111111111:secret:frappe-poc/admin-password" }
  }
}

mock_provider "random" {}

variables {
  vpc_id                     = "vpc-0123456789abcdef0"
  private_subnet_ids         = ["subnet-a", "subnet-b"]
  alb_subnet_ids             = ["subnet-a", "subnet-b"]
  site_name                  = "erp.example.com"
  ecr_repository_url         = "111111111111.dkr.ecr.us-east-1.amazonaws.com/frappe-poc"
  image_tag                  = "abc123"
  datadog_api_key_secret_arn = "arn:aws:secretsmanager:us-east-1:111111111111:secret:dd"
}

run "needs_a_certificate_or_a_zone" {
  command = plan

  expect_failures = [var.certificate_arn]
}

run "bring_your_own_certificate_and_dns" {
  command = apply

  variables {
    certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/existing"
  }

  assert {
    condition     = length(aws_acm_certificate.site) == 0 && length(aws_route53_record.site) == 0
    error_message = "With certificate_arn and no zone, Terraform must not create a cert or a DNS record."
  }

  assert {
    condition     = aws_lb_listener.https.certificate_arn == var.certificate_arn
    error_message = "The HTTPS listener must use the given certificate."
  }

  assert {
    condition = output.dns_record == {
      name  = "erp.example.com"
      type  = "CNAME"
      value = "internal-frappe-poc-123.us-east-1.elb.amazonaws.com"
    }
    error_message = "dns_record must tell the user which CNAME to create."
  }
}

run "route53_creates_certificate_and_record" {
  command = apply

  variables {
    route53_zone_id = "Z0123456789ABC"
  }

  assert {
    condition     = length(aws_acm_certificate.site) == 1 && length(aws_route53_record.cert_validation) == 1
    error_message = "With only a zone, Terraform must create and validate a cert."
  }

  assert {
    condition     = aws_lb_listener.https.certificate_arn == "arn:aws:acm:us-east-1:111111111111:certificate/created"
    error_message = "The HTTPS listener must use the validated cert."
  }

  assert {
    condition     = aws_route53_record.site[0].alias[0].name == aws_lb.this.dns_name
    error_message = "site_name must alias the ALB."
  }

  assert {
    condition     = output.dns_record == null
    error_message = "No manual DNS record when Route53 is managed."
  }
}

run "datadog_service_tag" {
  command = apply

  variables {
    certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/existing"
    datadog_service = "frappe-poc"
    environment     = "preview"
  }

  assert {
    condition = alltrue([
      for c in jsondecode(aws_ecs_task_definition.frappe.container_definitions) :
      c.logConfiguration.options.dd_service == "frappe-poc"
      if c.logConfiguration.logDriver == "awsfirelens"
    ])
    error_message = "Every log stream shipped to Datadog must be tagged service:frappe-poc."
  }

  assert {
    condition = alltrue([
      for c in jsondecode(aws_ecs_task_definition.frappe.container_definitions) :
      contains([for e in c.environment : e.value if e.name == "DD_SERVICE"], "frappe-poc")
      if contains(["gunicorn", "worker", "scheduler", "datadog-agent"], c.name)
    ])
    error_message = "Traced processes and the agent must carry DD_SERVICE=frappe-poc."
  }
}

run "without_datadog_logs_go_to_cloudwatch" {
  command = apply

  variables {
    certificate_arn            = "arn:aws:acm:us-east-1:111111111111:certificate/existing"
    datadog_api_key_secret_arn = null
  }

  assert {
    condition = toset([
      for c in jsondecode(aws_ecs_task_definition.frappe.container_definitions) : c.name
    ]) == toset(["migrate", "gunicorn", "socketio", "worker", "scheduler", "nginx"])
    error_message = "Without Datadog, the task runs only the Frappe containers."
  }

  assert {
    condition = alltrue([
      for c in jsondecode(aws_ecs_task_definition.frappe.container_definitions) :
      c.logConfiguration.logDriver == "awslogs"
      && c.logConfiguration.options["awslogs-group"] == "/ecs/frappe-poc"
    ])
    error_message = "Without Datadog, every container logs to the CloudWatch log group."
  }

  assert {
    condition = alltrue([
      for c in jsondecode(aws_ecs_task_definition.frappe.container_definitions) :
      !anytrue([for part in try(c.command, []) : strcontains(part, "ddtrace")])
      && length([for e in c.environment : e if startswith(e.name, "DD_")]) == 0
    ])
    error_message = "Without Datadog, nothing runs under ddtrace or carries DD_ settings."
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.app) == 1
    error_message = "Without Datadog, the app log group must exist."
  }
}

run "with_datadog_every_container_ships_through_firelens" {
  command = apply

  variables {
    certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/existing"
  }

  assert {
    condition = alltrue([
      for c in jsondecode(aws_ecs_task_definition.frappe.container_definitions) :
      c.logConfiguration.logDriver == "awsfirelens"
      if c.name != "log_router"
    ])
    error_message = "With Datadog, every container except the router logs through FireLens."
  }

  assert {
    condition     = length(aws_cloudwatch_log_group.app) == 0
    error_message = "With Datadog, no app log group is created."
  }
}

run "data_stores_default_to_the_task_subnets" {
  command = apply

  variables {
    certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/existing"
  }

  assert {
    condition = (
      toset(aws_db_subnet_group.this.subnet_ids) == toset(var.private_subnet_ids)
      && toset(aws_elasticache_subnet_group.this.subnet_ids) == toset(var.private_subnet_ids)
      && toset(keys(aws_efs_mount_target.sites)) == toset(var.private_subnet_ids)
    )
    error_message = "Without data_subnet_ids, RDS, Redis and EFS use the task subnets."
  }
}

run "data_stores_in_isolated_subnets" {
  command = apply

  variables {
    certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/existing"
    data_subnet_ids = ["subnet-db-a", "subnet-db-b"]
  }

  assert {
    condition = (
      toset(aws_db_subnet_group.this.subnet_ids) == toset(["subnet-db-a", "subnet-db-b"])
      && toset(aws_elasticache_subnet_group.this.subnet_ids) == toset(["subnet-db-a", "subnet-db-b"])
      && toset(keys(aws_efs_mount_target.sites)) == toset(["subnet-db-a", "subnet-db-b"])
    )
    error_message = "RDS, Redis and EFS must use data_subnet_ids when set."
  }

  assert {
    condition     = toset(aws_ecs_service.frappe.network_configuration[0].subnets) == toset(var.private_subnet_ids)
    error_message = "The task stays in the private subnets."
  }
}
