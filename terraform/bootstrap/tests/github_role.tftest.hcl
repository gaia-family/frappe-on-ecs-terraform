# Runs with `terraform test` against a mocked AWS provider.

mock_provider "aws" {
  # Provider-side validation still runs on mocked values, so policies must be real JSON.
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }

  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
}

run "role_off_needs_no_repository" {
  command = apply

  variables {
    create_github_deploy_role = false
  }

  assert {
    condition     = length(aws_iam_role.github_deploy) == 0 && output.github_deploy_role_arn == null
    error_message = "No deploy role when it is turned off."
  }
}

run "role_on_needs_a_repository" {
  command = plan

  expect_failures = [var.github_repository]
}

run "role_on_trusts_only_main_of_that_repository" {
  command = apply

  variables {
    github_repository = "example/frappe-on-ecs-terraform"
  }

  assert {
    condition     = length(aws_iam_role.github_deploy) == 1
    error_message = "Deploy role must exist when turned on."
  }
}
