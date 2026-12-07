# Copy to a GitHub Actions variable named STACK_TFVARS (see README).
# None of these are secrets.

aws_region         = "us-east-1"
vpc_id             = "vpc-0123456789abcdef0"
private_subnet_ids = ["subnet-aaaa", "subnet-bbbb"]
# Optional: isolated subnets for RDS, Redis and EFS (same AZs as above).
# data_subnet_ids  = ["subnet-cccc", "subnet-dddd"]
alb_subnet_ids     = ["subnet-aaaa", "subnet-bbbb"]
alb_internal       = true
site_name          = "frappe-poc.example.com"
ecr_repository_url = "111111111111.dkr.ecr.us-east-1.amazonaws.com/frappe-poc"

# TLS and DNS: set one of these (see README).
certificate_arn = "arn:aws:acm:us-east-1:111111111111:certificate/00000000-0000-0000-0000-000000000000"
# route53_zone_id = "Z0123456789ABCDEFGHIJ"

# Optional: Datadog APM and logs. Leave datadog_api_key_secret_arn out to log
# to CloudWatch instead.
datadog_service            = "frappe"
environment                = "poc"
datadog_api_key_secret_arn = "arn:aws:secretsmanager:us-east-1:111111111111:secret:frappe-poc/datadog-api-key-AbCdEf"
