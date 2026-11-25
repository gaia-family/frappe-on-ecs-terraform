variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  description = "Prefix for every resource. The stack root must use the same value."
  type        = string
  default     = "frappe-poc"
}

variable "github_repository" {
  description = "owner/name of the repository allowed to deploy."
  type        = string
}

variable "create_github_oidc_provider" {
  description = "An account can only have one GitHub OIDC provider. Set false if yours already exists."
  type        = bool
  default     = false
}

variable "tags" {
  type    = map(string)
  default = { project = "frappe-poc" }
}
