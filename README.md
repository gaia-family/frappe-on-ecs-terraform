# Frappe on AWS ECS, in Terraform

A barebones setup for Frappe v15 on ECS Fargate, deployed from GitHub Actions,
with optional Datadog APM and logs. It assumes you already have a VPC with private
subnets that can reach the internet (NAT or endpoints).

> **Status: proof of concept.** Tested end to end on AWS: first boot, login,
> files, background jobs, realtime, and a rolling deploy with zero failed
> requests. The defaults favor a clean teardown over durability. Before you
> put real data on it, in `terraform/stack/data.tf` turn on
> `deletion_protection` and `multi_az`, set `skip_final_snapshot = false`,
> raise `backup_retention_period`, and add backups for the EFS file system
> (AWS Backup).

## What it creates

- **ALB** with HTTPS, sticky sessions for Socket.IO
- **TLS and DNS** that work with any DNS provider (see below)
- **ECS service with one Fargate task** holding six containers, eight with Datadog:
  - `migrate` configures `sites/`, creates the site on first boot, runs `bench migrate`, then exits
  - `nginx`, `gunicorn`, `socketio`, `worker`, `scheduler`: the usual Frappe processes
  - `datadog-agent` and `log_router` (Fluent Bit), only with Datadog on: traces, metrics and logs to Datadog.
    Without Datadog, every container logs to the `/ecs/<name>` CloudWatch log group
- **RDS MariaDB 10.11** (master password managed by RDS in Secrets Manager)
- **ElastiCache Redis 7.1**, one node, TLS on (cache, queue and Socket.IO share it)
- **EFS** mounted at `sites/` in every container (site config and uploaded files)
- **Secrets Manager** for the Administrator password
- **IAM** roles for ECS, and optionally one for GitHub Actions (OIDC, main branch only)

Roughly $90/month in us-east-1 at the default sizes, before Datadog.

## Layout

```
image/                  Dockerfile (Frappe v15 + ddtrace), apps.json and migrate.sh
terraform/bootstrap/    state bucket, ECR repository, GitHub deploy role (apply once, by hand)
terraform/stack/        everything else (applied by CI on every push to main)
.github/workflows/      build image, terraform apply, verify the new task is live
```

## First deploy

1. Using Datadog? Create the API key secret (kept out of Terraform state on
   purpose) and put its ARN in `datadog_api_key_secret_arn`. Skip this step to
   run without Datadog.

   ```bash
   aws secretsmanager create-secret --name frappe-poc/datadog-api-key --secret-string "$DD_API_KEY"
   ```

2. Apply the bootstrap root with admin credentials:

   ```bash
   cd terraform/bootstrap
   terraform init
   terraform apply -var github_repository=<owner>/<repo>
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

5. If you brought your own certificate, create the record from the
   `dns_record` output at your DNS provider. Then log in as `Administrator`.
   The password is in the `frappe-poc/admin-password` secret.

To deploy from your own machine instead of CI, apply bootstrap with
`-var create_github_deploy_role=false`, push the image to the ECR repository
yourself, and run `terraform apply` in `terraform/stack` with your tfvars and
`-var image_tag=<tag>`. Without the Actions variables, the deploy workflow
skips itself and only runs the checks.

## TLS and DNS

Set one of these in your tfvars:

| You have | Set | Terraform creates |
|---|---|---|
| A certificate in ACM, DNS anywhere (Cloudflare, Vercel, your registrar) | `certificate_arn` | Nothing. Add the CNAME from the `dns_record` output yourself. |
| A Route53 hosted zone for the domain | `route53_zone_id` | The certificate, its validation record, and an alias record to the ALB |

Setting neither fails the plan with a message saying which to pick. With
both set, Terraform uses your certificate and still manages the Route53 record.

## Datadog (optional)

Leave `datadog_api_key_secret_arn` unset and the task runs without Datadog:
no sidecars, no APM, and logs go to CloudWatch. Set it and you get the
following.

Traces, logs and container metrics are tagged with `service`, `env` and
`version` (the image tag). Set `datadog_service` and `environment` so a
deploy is easy to tell apart from anything else in your Datadog org, for
example `datadog_service = "frappe-poc"` and `environment = "poc"`. A new
service or env needs no setup in Datadog; it appears once data arrives.

The only Datadog setup is an API key (Organization Settings, API Keys, New
Key), stored in Secrets Manager as in step 1. Give the deploy its own key so
it can be revoked without touching anything else.

## Extra apps

The image is bare Frappe. To add apps such as ERPNext or HRMS, list them in
`image/apps.json`, pinned to a tag, each after the apps it depends on:

```json
[
  {"url": "https://github.com/frappe/erpnext", "branch": "v15.128.0"},
  {"url": "https://github.com/frappe/hrms", "branch": "v15.64.11"}
]
```

The image build fetches them and builds their assets. On the next deploy,
`migrate.sh` installs every app the site doesn't have yet, then migrates.
To remove an app, run `bench --site <site> uninstall-app <app>` first (see
the console command below), then take it out of `apps.json`.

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

Every pull request runs `terraform fmt`, `validate` and `test`, `tflint`
(with the AWS ruleset), `shellcheck` and a `trivy` misconfiguration scan.
`terraform test` runs `tests/*.tftest.hcl` in each root against a mocked AWS
provider: it checks which resources each set of inputs produces (for example
both TLS modes) without creating anything. The deploy
workflow runs the same checks before it builds. None of them need AWS
credentials. To run them locally:

```bash
docker run --rm -v "$PWD":/w -w /w hashicorp/terraform:1.17.2 fmt -recursive -check terraform
docker run --rm -v "$PWD":/w -w /w/terraform/stack hashicorp/terraform:1.17.2 test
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
- **Scheduler after the setup wizard.** A new site is created in Frappe's
  default time zone (Asia/Kolkata), and its scheduled jobs are stamped in it.
  When the setup wizard then sets a zone behind that, such as any European or
  US zone, scheduled jobs wait until the wall clock catches up with those
  stamps: about 5.5 hours for London, 13.5 for US Pacific. This is upstream
  Frappe behavior; background jobs you enqueue still run straight away.

## License

MIT, see [LICENSE](LICENSE).
