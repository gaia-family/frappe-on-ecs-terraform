variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "name" {
  description = "Prefix for every resource. The stack root must use the same value."
  type        = string
  default     = "frappe-poc"
}

variable "create_github_deploy_role" {
  description = "Create the IAM role GitHub Actions assumes to deploy. Set false to deploy from your own machine."
  type        = bool
  default     = true
}

variable "github_repository" {
  description = "owner/name of the repository allowed to deploy. Required when create_github_deploy_role is true."
  type        = string
  default     = null

  validation {
    condition     = !var.create_github_deploy_role || var.github_repository != null
    error_message = "Set github_repository (owner/name), or set create_github_deploy_role = false."
  }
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
