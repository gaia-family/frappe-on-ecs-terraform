# The three things that hold state: MariaDB, Redis and the shared sites/ volume.
# None of them needs the internet, so they can live in isolated subnets.

locals {
  data_subnet_ids = var.data_subnet_ids != null ? var.data_subnet_ids : var.private_subnet_ids
}

# MariaDB

resource "aws_db_subnet_group" "this" {
  name       = var.name
  subnet_ids = local.data_subnet_ids
}

# Frappe checks these at new-site and refuses anything but utf8mb4.
resource "aws_db_parameter_group" "this" {
  name   = var.name
  family = "mariadb10.11"

  parameter {
    name  = "character_set_server"
    value = "utf8mb4"
  }

  parameter {
    name  = "collation_server"
    value = "utf8mb4_unicode_ci"
  }
}

# PoC: short backups and no deletion protection so it tears down cleanly.
#trivy:ignore:AWS-0077
#trivy:ignore:AWS-0177
resource "aws_db_instance" "this" {
  identifier     = var.name
  engine         = "mariadb"
  engine_version = "10.11"
  instance_class = var.db_instance_class

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  # RDS keeps the master password in Secrets Manager and rotates it.
  # The task reads it from there; it never appears in Terraform state.
  username                    = "admin"
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.this.name
  parameter_group_name   = aws_db_parameter_group.this.name
  vpc_security_group_ids = [aws_security_group.data["db"].id]

  backup_retention_period = 1
  apply_immediately       = true

  # PoC settings: easy to tear down. Flip all three for anything real.
  multi_az            = false
  deletion_protection = false
  skip_final_snapshot = true
}

# Redis
# One node serves Frappe's cache, its RQ queues and Socket.IO pub/sub.

resource "aws_elasticache_subnet_group" "this" {
  name       = var.name
  subnet_ids = local.data_subnet_ids
}

resource "aws_elasticache_replication_group" "this" {
  replication_group_id = var.name
  description          = "Frappe cache, queue and socketio"
  engine               = "redis"
  engine_version       = "7.1"
  node_type            = var.redis_node_type
  num_cache_clusters   = 1
  port                 = 6379

  subnet_group_name  = aws_elasticache_subnet_group.this.name
  security_group_ids = [aws_security_group.data["redis"].id]

  # TLS on: Frappe then needs rediss:// URLs.
  transit_encryption_enabled = true
  at_rest_encryption_enabled = true
  automatic_failover_enabled = false
  apply_immediately          = true
}

# EFS for sites/
# Every container in every task sees the same site_config.json, common config
# and uploaded files. Built assets stay in the image.

resource "aws_efs_file_system" "sites" {
  creation_token   = "${var.name}-sites"
  encrypted        = true
  performance_mode = "generalPurpose"
  throughput_mode  = "elastic"

  tags = { Name = "${var.name}-sites" }
}

resource "aws_efs_mount_target" "sites" {
  for_each        = toset(local.data_subnet_ids)
  file_system_id  = aws_efs_file_system.sites.id
  subnet_id       = each.value
  security_groups = [aws_security_group.data["efs"].id]
}

# The image runs as uid 1000. The access point makes every NFS call use that
# identity and roots the mount at /sites, created with the right owner.
resource "aws_efs_access_point" "sites" {
  file_system_id = aws_efs_file_system.sites.id

  posix_user {
    uid = 1000
    gid = 1000
  }

  root_directory {
    path = "/sites"

    creation_info {
      owner_uid   = 1000
      owner_gid   = 1000
      permissions = "0775"
    }
  }
}
