# Frappe on AWS ECS, in Terraform

A barebones setup for Frappe v15 on ECS Fargate, deployed from GitHub Actions,
with Datadog APM and logs. It assumes you already have a VPC with private
subnets that can reach the internet (NAT or endpoints).

## What it creates

- **ALB** with HTTPS (your ACM certificate), sticky sessions for Socket.IO
- **ECS service with one Fargate task** holding eight containers:
  - `migrate` configures `sites/`, creates the site on first boot, runs `bench migrate`, then exits
  - `nginx`, `gunicorn`, `socketio`, `worker`, `scheduler`: the usual Frappe processes
  - `datadog-agent` and `log_router` (Fluent Bit): traces, metrics and logs to Datadog
- **RDS MariaDB 10.11** (master password managed by RDS in Secrets Manager)
- **ElastiCache Redis 7.1**, one node, TLS on (cache, queue and Socket.IO share it)
- **EFS** mounted at `sites/` in every container (site config and uploaded files)
- **Secrets Manager** for the Administrator password
- **IAM** roles for ECS, and one for GitHub Actions (OIDC, main branch only)

Roughly $90/month in us-east-1 at the default sizes, before Datadog.

## Layout

```
image/                  Dockerfile (Frappe v15 + ddtrace) and migrate.sh
terraform/bootstrap/    state bucket, ECR repository, GitHub deploy role (apply once, by hand)
terraform/stack/        everything else (applied by CI on every push to main)
.github/workflows/      build image, terraform apply, verify the new task is live
```

## First deploy

1. Create the Datadog API key secret (kept out of Terraform state on purpose):

   ```bash
   aws secretsmanager create-secret --name frappe-poc/datadog-api-key --secret-string "$DD_API_KEY"
   ```

2. Apply the bootstrap root with admin credentials:

   ```bash
   cd terraform/bootstrap
   terraform init
   terraform apply -var github_repository=gaia-family/frappe-on-ecs-terraform
   ```

   Set `-var create_github_oidc_provider=true` if the account has no GitHub OIDC provider yet.

3. In the GitHub repository, add these Actions variables (Settings, Secrets and variables, Variables):

   | Variable | Value |
   |---|---|
   | `AWS_REGION` | e.g. `us-east-1` |
   | `AWS_DEPLOY_ROLE_ARN` | bootstrap output `github_deploy_role_arn` |
   | `ECR_REPOSITORY_URL` | bootstrap output `ecr_repository_url` |
   | `TF_STATE_BUCKET` | bootstrap output `tf_state_bucket` |
   | `STACK_TFVARS` | contents of `terraform/stack/example.tfvars`, filled in |

4. Push to `main`. The first run takes 15 to 25 minutes: RDS and ElastiCache
   take about 10 minutes to create, then `bench new-site` runs in the task.

5. Point a DNS record for `site_name` at the `alb_dns_name` output, then log in
   as `Administrator`. The password is in the `frappe-poc/admin-password` secret.

## Day to day

- **Deploy:** push to `main`. A failed migration stops the task, ECS rolls
  back, and the workflow's last step fails because the new task definition
  isn't the one running.
- **Bench console:**

  ```bash
  aws ecs execute-command --cluster frappe-poc --task TASK_ID --container gunicorn --interactive --command "bench --site SITE console"
  ```

- **Tear down:** `terraform destroy` in `terraform/stack`, then in `terraform/bootstrap`
  (empty the ECR repository and state bucket first).

## Checks

Every pull request runs `terraform fmt` and `validate`, `tflint` (with the
AWS ruleset), `shellcheck` and a `trivy` misconfiguration scan. The deploy
workflow runs the same checks before it builds. None of them need AWS
credentials. To run them locally:

```bash
docker run --rm -v "$PWD":/w -w /w hashicorp/terraform:1.17.2 fmt -recursive -check terraform
docker run --rm -v "$PWD":/data -w /data --entrypoint sh ghcr.io/terraform-linters/tflint:v0.66.0 -c 'tflint --init && tflint --recursive --config /data/.tflint.hcl'
docker run --rm -v "$PWD":/mnt koalaman/shellcheck:v0.11.0 image/migrate.sh
docker run --rm -v "$PWD":/src aquasec/trivy:0.76.2 config --severity MEDIUM,HIGH,CRITICAL --exit-code 1 /src/terraform
```

Deliberate PoC trade-offs (no deletion protection, open egress for the task)
are ignored inline with `#trivy:ignore`, next to a comment saying why.

## Things that bite

- **Site name.** Frappe picks the site from the Host header, and ALB health
  checks send the task's IP. nginx pins `X-Frappe-Site-Name` to the site.
- **Assets.** `sites/` is EFS, so built assets live in the image and
  `migrate.sh` symlinks `sites/assets` to them on every start.
- **Config writes.** Old tasks keep reading `sites/` during a deploy, so
  `migrate.sh` writes config files to a temp file and renames them.
- **One task.** `desired_count = 1` is what keeps the scheduler and the
  migration single. To scale out, run the scheduler in one place only and put
  a lock around `migrate.sh`.
- **RDS.** No SUPER privilege, and the app connects from another host, so
  `new-site` uses `--mariadb-user-host-login-scope=%`. Character set must be
  utf8mb4 (the parameter group sets it).
- **Redis TLS.** With transit encryption on, every Redis URL must be `rediss://`.
