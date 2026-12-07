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

variable "datadog_service" {
  description = "Datadog service tag. Change it when the Datadog org already has a service called frappe."
  type        = string
  default     = "frappe"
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
  description = "Subnets for the task. Need a route to ECR, Datadog and Docker Hub (NAT or endpoints)."
  type        = list(string)
}

variable "data_subnet_ids" {
  description = "Subnets for RDS, Redis and EFS, e.g. isolated subnets with no internet route. Must span the same AZs as private_subnet_ids. Defaults to private_subnet_ids."
  type        = list(string)
  default     = null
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

# DNS and TLS: set one of these two.
#
#   certificate_arn   You have a cert and manage DNS yourself, with any
#                     provider. Create the record from the dns_record output.
#   route53_zone_id   Your DNS is in Route53. Terraform creates the cert,
#                     validates it and creates the record.

variable "certificate_arn" {
  description = "Existing ACM certificate covering site_name. Leave null to have Terraform create one in route53_zone_id."
  type        = string
  default     = null

  validation {
    condition     = var.certificate_arn != null || var.route53_zone_id != null
    error_message = "Set certificate_arn (bring your own cert, any DNS provider) or route53_zone_id (Terraform creates the cert and DNS record)."
  }
}

variable "route53_zone_id" {
  description = "Route53 hosted zone for site_name. When set, Terraform creates the DNS record, and the certificate too unless certificate_arn is set."
  type        = string
  default     = null
}

# The site

variable "site_name" {
  description = "Hostname users browse to, e.g. erp.example.com."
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
  description = "Secrets Manager secret holding the bare Datadog API key, created outside Terraform so the key never lands in state. Leave null to run without Datadog: logs then go to CloudWatch and there is no APM."
  type        = string
  default     = null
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
