plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

# Catches AWS-specific mistakes validate can't: invalid instance types,
# engine versions, and similar.
plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}
