variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  description = "Prefix for every resource. Must match the bootstrap root."
  type        = string
  default     = "frappe-poc"
}

variable "environment" {
  description = "Datadog env tag."
  type        = string
  default     = "poc"
}

variable "tags" {
  type    = map(string)
  default = { project = "frappe-poc" }
}

# Networking you already have

variable "vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  description = "Subnets for the task, RDS, Redis and EFS. Need a route to ECR, Datadog and Docker Hub (NAT or endpoints)."
  type        = list(string)
}

variable "alb_subnet_ids" {
  description = "Public subnets for an internet-facing ALB, or private ones for an internal ALB."
  type        = list(string)
}

variable "alb_internal" {
  description = "true puts the ALB on private IPs only (reach it through your VPN or Twingate)."
  type        = bool
  default     = true
}

variable "alb_ingress_cidrs" {
  description = "Who may reach the ALB. Defaults to the VPC CIDR when empty."
  type        = list(string)
  default     = []
}

variable "certificate_arn" {
  description = "ACM certificate covering site_name."
  type        = string
}

# The site

variable "site_name" {
  description = "Hostname users browse to. Point a DNS record at the alb_dns_name output."
  type        = string
}

variable "ecr_repository_url" {
  description = "From the bootstrap root's ecr_repository_url output."
  type        = string
}

variable "image_tag" {
  description = "Set by CI to the commit SHA."
  type        = string
}

# Sizing

variable "task_cpu" {
  type    = number
  default = 1024
}

variable "task_memory" {
  type    = number
  default = 4096
}

variable "gunicorn_workers" {
  type    = number
  default = 2
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "redis_node_type" {
  type    = string
  default = "cache.t4g.micro"
}

# Datadog

variable "datadog_api_key_secret_arn" {
  description = "Secrets Manager secret holding the bare Datadog API key. Created outside Terraform so the key never lands in state."
  type        = string
}

variable "datadog_site" {
  type    = string
  default = "datadoghq.com"
}

variable "datadog_agent_image" {
  type    = string
  default = "public.ecr.aws/datadog/agent:7.81.2"
}

variable "fluent_bit_image" {
  description = "aws-for-fluent-bit, pinned by digest because its tags are not plain semver."
  type        = string
  default     = "amazon/aws-for-fluent-bit@sha256:746d2e691bd59fff8be86259388828c1bcbcf67ba8ad3740714685f022e61b66"
}
