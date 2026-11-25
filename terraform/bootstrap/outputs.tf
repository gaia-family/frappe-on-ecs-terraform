output "tf_state_bucket" {
  value = aws_s3_bucket.tf_state.bucket
}

output "ecr_repository_url" {
  value = aws_ecr_repository.frappe.repository_url
}

output "github_deploy_role_arn" {
  value = aws_iam_role.github_deploy.arn
}
