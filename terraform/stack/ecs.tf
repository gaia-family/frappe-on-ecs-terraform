# One ECS service running one task. The task holds every Frappe process as
# its own container:
#
#   migrate        configures sites/, creates the site once, runs bench migrate, exits
#   gunicorn       Frappe web workers on :8000
#   socketio       Frappe realtime on :9000
#   worker         RQ worker for all queues
#   scheduler      bench schedule (must run exactly once, hence desired_count = 1)
#   nginx          :8080, static files, X-Accel-Redirect, proxies to gunicorn and socketio
#
# With Datadog on (datadog_api_key_secret_arn set), two sidecars join them:
#
#   log_router     Fluent Bit (FireLens), ships every container's stdout to Datadog
#   datadog-agent  receives APM traces on localhost:8126, collects task metrics
#
# With Datadog off, every container logs to one CloudWatch log group instead.
#
# All containers share the task's network namespace, so they talk over localhost.

locals {
  image      = "${var.ecr_repository_url}:${var.image_tag}"
  bench      = "/home/frappe/frappe-bench"
  sites_path = "${local.bench}/sites"
  redis_url  = "rediss://${aws_elasticache_replication_group.this.primary_endpoint_address}:6379"
  datadog    = var.datadog_api_key_secret_arn != null

  sites_mount = [{
    sourceVolume  = "sites"
    containerPath = local.sites_path
    readOnly      = false
  }]

  # Unified service tagging: lets Datadog tie traces, logs and metrics
  # together and mark each deploy by version.
  dd_service = var.datadog_service
  dd_tags    = "env:${var.environment},service:${local.dd_service},version:${var.image_tag}"

  dd_env = local.datadog ? [
    { name = "DD_ENV", value = var.environment },
    { name = "DD_SERVICE", value = local.dd_service },
    { name = "DD_VERSION", value = var.image_tag },
  ] : []

  # Python processes: traces go to the agent sidecar, trace IDs go into logs,
  # and a trace follows a request into the RQ job it enqueues.
  python_env = local.datadog ? concat(local.dd_env, [
    { name = "DD_LOGS_INJECTION", value = "true" },
    { name = "DD_RQ_DISTRIBUTED_TRACING_ENABLED", value = "true" },
  ]) : []

  # Without an agent to send traces to, run the processes unwrapped.
  ddtrace_run = local.datadog ? ["${local.bench}/env/bin/ddtrace-run"] : []

  # What `bench worker` and `bench schedule` run under the hood. Calling it
  # directly keeps ddtrace in the bench virtualenv: wrapping the `bench` CLI
  # would load ddtrace into the system Python, where it isn't installed.
  frappe_cli = concat(local.ddtrace_run, ["${local.bench}/env/bin/python", "-m", "frappe.utils.bench_helper", "frappe"])

  # Every app container logs either through FireLens to Datadog, or straight
  # to CloudWatch, one stream per container per task.
  log_config = {
    for source in ["python", "nginx", "nodejs", "bash", "datadog-agent"] : source => local.datadog ? {
      logDriver = "awsfirelens"
      options = {
        Name       = "datadog"
        Host       = "http-intake.logs.${var.datadog_site}"
        TLS        = "on"
        compress   = "gzip"
        provider   = "ecs"
        dd_service = local.dd_service
        dd_source  = source
        dd_tags    = local.dd_tags
      }
      secretOptions = [{
        name      = "apikey"
        valueFrom = var.datadog_api_key_secret_arn
      }]
      } : {
      logDriver = "awslogs"
      options = {
        awslogs-group         = one(aws_cloudwatch_log_group.app[*].name)
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "frappe"
      }
      secretOptions = []
    }
  }

  after_log_router = local.datadog ? [{ containerName = "log_router", condition = "START" }] : []

  # App containers wait for migrate to exit 0. If it fails, they never start,
  # the task stops, and the circuit breaker rolls the deploy back.
  after_migrate = concat(
    local.after_log_router,
    local.datadog ? [{ containerName = "datadog-agent", condition = "START" }] : [],
    [{ containerName = "migrate", condition = "SUCCESS" }],
  )

  # A for-filter rather than `cond ? [..] : []`: the two containers have
  # different shapes, which a conditional can't unify with an empty list.
  datadog_containers = [for c in [
    {
      name              = "log_router"
      image             = var.fluent_bit_image
      essential         = true
      memoryReservation = 64
      firelensConfiguration = {
        type = "fluentbit"
        options = {
          "enable-ecs-log-metadata" = "true"
          # Ships inside the image: parses JSON log lines into fields.
          "config-file-type"  = "file"
          "config-file-value" = "/fluent-bit/configs/parse-json.conf"
        }
      }
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.log_router.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "log_router"
        }
      }
    },
    {
      name              = "datadog-agent"
      image             = var.datadog_agent_image
      essential         = false
      memoryReservation = 256
      dependsOn         = local.after_log_router
      environment = concat(local.dd_env, [
        { name = "ECS_FARGATE", value = "true" },
        { name = "DD_SITE", value = var.datadog_site },
        { name = "DD_APM_ENABLED", value = "true" },
      ])
      secrets = [
        { name = "DD_API_KEY", valueFrom = var.datadog_api_key_secret_arn },
      ]
      logConfiguration = local.log_config["datadog-agent"]
    },
  ] : c if local.datadog]

  app_containers = [
    {
      name        = "migrate"
      image       = local.image
      essential   = false
      command     = ["/usr/local/bin/migrate.sh"]
      dependsOn   = local.after_log_router
      mountPoints = local.sites_mount
      environment = [
        { name = "SITE_NAME", value = var.site_name },
        { name = "DB_HOST", value = aws_db_instance.this.address },
        { name = "DB_PORT", value = tostring(aws_db_instance.this.port) },
        { name = "REDIS_URL", value = local.redis_url },
      ]
      secrets = [
        { name = "DB_ROOT_USER", valueFrom = "${local.db_master_secret_arn}:username::" },
        { name = "DB_ROOT_PASSWORD", valueFrom = "${local.db_master_secret_arn}:password::" },
        { name = "ADMIN_PASSWORD", valueFrom = aws_secretsmanager_secret.admin_password.arn },
      ]
      logConfiguration = local.log_config["bash"]
    },
    {
      name      = "gunicorn"
      image     = local.image
      essential = true
      command = concat(local.ddtrace_run, [
        "${local.bench}/env/bin/gunicorn",
        "--chdir=${local.sites_path}",
        "--bind=0.0.0.0:8000",
        "--workers=${var.gunicorn_workers}",
        "--threads=4",
        "--worker-class=gthread",
        "--worker-tmp-dir=/dev/shm",
        "--timeout=120",
        "--preload",
        "frappe.app:application",
      ])
      dependsOn        = local.after_migrate
      mountPoints      = local.sites_mount
      environment      = local.python_env
      logConfiguration = local.log_config["python"]
    },
    {
      name             = "socketio"
      image            = local.image
      essential        = true
      command          = ["node", "${local.bench}/apps/frappe/socketio.js"]
      workingDirectory = local.bench
      dependsOn        = local.after_migrate
      mountPoints      = local.sites_mount
      environment      = local.dd_env
      logConfiguration = local.log_config["nodejs"]
    },
    {
      name             = "worker"
      image            = local.image
      essential        = true
      command          = concat(local.frappe_cli, ["worker", "--queue", "short,default,long"])
      workingDirectory = local.sites_path
      dependsOn        = local.after_migrate
      mountPoints      = local.sites_mount
      environment      = local.python_env
      logConfiguration = local.log_config["python"]
    },
    {
      name             = "scheduler"
      image            = local.image
      essential        = true
      command          = concat(local.frappe_cli, ["schedule"])
      workingDirectory = local.sites_path
      dependsOn        = local.after_migrate
      mountPoints      = local.sites_mount
      environment      = local.python_env
      logConfiguration = local.log_config["python"]
    },
    {
      name         = "nginx"
      image        = local.image
      essential    = true
      command      = ["nginx-entrypoint.sh"]
      dependsOn    = local.after_migrate
      mountPoints  = local.sites_mount
      portMappings = [{ containerPort = 8080, protocol = "tcp" }]
      environment = concat(local.dd_env, [
        { name = "BACKEND", value = "127.0.0.1:8000" },
        { name = "SOCKETIO", value = "127.0.0.1:9000" },
        { name = "NGINX_LISTEN_PORT", value = "8080" },
        # Frappe picks the site from this header. Pinning it means the ALB
        # health check (Host = task IP) and any alias hostname still resolve.
        { name = "FRAPPE_SITE_NAME_HEADER", value = var.site_name },
        # The ALB terminates TLS; trust its X-Forwarded-* from inside the VPC.
        { name = "TRUST_UPSTREAM_FORWARDED_PROTO", value = "on" },
        { name = "UPSTREAM_REAL_IP_ADDRESS", value = data.aws_vpc.this.cidr_block },
        { name = "UPSTREAM_REAL_IP_RECURSIVE", value = "on" },
      ])
      healthCheck = {
        command     = ["CMD-SHELL", "curl -fsS http://127.0.0.1:8080/api/method/ping || exit 1"]
        interval    = 15
        timeout     = 5
        retries     = 3
        startPeriod = 120
      }
      logConfiguration = local.log_config["nginx"]
    },
  ]

  containers = concat(local.datadog_containers, local.app_containers)
}

resource "aws_ecs_cluster" "this" {
  name = var.name
}

resource "aws_cloudwatch_log_group" "log_router" {
  name              = "/ecs/${var.name}/log_router"
  retention_in_days = 14
}

# App logs when Datadog is off.
resource "aws_cloudwatch_log_group" "app" {
  count             = local.datadog ? 0 : 1
  name              = "/ecs/${var.name}"
  retention_in_days = 14
}

resource "aws_ecs_task_definition" "frappe" {
  family                   = var.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  volume {
    name = "sites"

    efs_volume_configuration {
      file_system_id     = aws_efs_file_system.sites.id
      transit_encryption = "ENABLED"

      authorization_config {
        access_point_id = aws_efs_access_point.sites.id
        iam             = "ENABLED"
      }
    }
  }

  container_definitions = jsonencode(local.containers)
}

resource "aws_ecs_service" "frappe" {
  name            = var.name
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.frappe.arn
  launch_type     = "FARGATE"

  # Exactly one task: one scheduler, one migrate. Scaling out needs a
  # scheduler toggle and a migrate lock first.
  desired_count = 1

  # Start the new task before stopping the old one.
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # First boot runs bench new-site, which takes several minutes.
  health_check_grace_period_seconds = 1200

  enable_execute_command = true
  propagate_tags         = "SERVICE"

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.nginx.arn
    container_name   = "nginx"
    container_port   = 8080
  }

  # terraform apply returns only once the new task is healthy.
  wait_for_steady_state = true

  timeouts {
    create = "40m"
    update = "40m"
  }

  depends_on = [
    aws_lb_listener.https,
    aws_efs_mount_target.sites,
  ]
}
