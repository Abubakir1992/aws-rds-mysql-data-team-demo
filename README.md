# AWS lead intake / data-team demo

A standalone Terraform lab for **fictional records only**. It only accepts fictional NANP numbers in the 555-0100–0199 range. It uses new VPCs and state, not Motohaus or any employer code. No messaging queues, topics, scheduled event routing, email, or geolocation. The app never asks for or logs a location. AWS necessarily records region and may record source IP in its standard CloudTrail management events.

```text
Public HTML form -> HTTPS HTTP API -> Intake Lambda -> private RDS MySQL 8.4
Staff HTML page  -> Cognito login -> JWT HTTP API -> Viewer Lambda -> same MySQL
                                                       ├── paginated records
                                                       └── total + 14 daily counts
Platform EC2 + web/intake/API CloudWatch Logs -> Firehose -> platform S3
Data EC2 + viewer/MySQL error CloudWatch Logs -> Firehose -> data S3
AWS account management events -> multi-region CloudTrail -> separate account S3
```

| Component | Platform | Data |
|---|---|---|
| EC2 region | `us-east-1` default | `us-west-2` default |
| Host storage | 8 GiB encrypted data EBS at `/mnt/team-ebs` and own encrypted EFS at `/mnt/team-efs` | Same design; different volumes, filesystem and VPC |
| Service | Public form and intake | Login-protected viewer and aggregate analytics |
| Logs | EC2 boot/system/auth/audit/storage/app; HTTP access; web and intake Lambda | Same EC2 sources; viewer Lambda; RDS MySQL engine error log |

The app, database, and CloudWatch/Firehose/S3 archive pipeline live in the primary region. The data-team host sends its logs to that region; volume and filesystem stay with its host. EC2 has no inbound rules or SSH keys. Public IPv4 exists only for HTTPS outbound bootstrap and SSM; this avoids a NAT gateway for the lab. Use Session Manager, not SSH. The RDS subnet group and Lambda subnets have no public route; only the two database handlers can reach MySQL over TLS and Secrets Manager through an interface endpoint. The public HTML handler has no database permissions. The AWS-managed RDS credential stays in Secrets Manager, not Terraform state. The two database handlers share that credential in this demo; use separately scoped database identities, tighter IAM policy boundaries, bot controls, comprehensive tests, and an approved retention policy before considering real data.

## Apply in the intended AWS account

Requires Terraform 1.11+, AWS CLI v2, egress to the provider registry and AWS APIs, and authorized AWS credentials with permissions for the resources in this project. Do not use a company account or place real phone numbers in the app.

1. Review the billable resources: one small RDS instance, two EC2 instances/public IPv4 addresses, two-AZ Secrets Manager interface endpoint, EBS, EFS, Lambda, API Gateway, Cognito, CloudWatch, Firehose, S3 and possibly an additional CloudTrail management-event copy. See [AWS Pricing Calculator](https://calculator.aws/). Deletion protection is off for the default **disposable** configuration.
2. Check your AWS identity with `aws sts get-caller-identity --query Account --output text`. Copy `terraform.tfvars.example` to `terraform.tfvars` and update `target_account_id`. The provider will reject a different account. Use a unique project name if you already created another copy.
3. Check region availability and policies. Run the integrated read-only preflight below. Change the regions in the example if desired; select different regions. If an existing/organization trail covers the account, consider disabling `enable_account_trail` rather than paying for duplicate events or hitting organization policy. Disabling it leaves the two team archives intact; it doesn't change existing trails.
4. Run `terraform init`, `terraform fmt -check -recursive`, `terraform validate`, and `terraform test`. Then run `terraform plan -out=apply.tfplan`, review the resources and account, and `terraform apply apply.tfplan`. Use a new state separate from Motohaus; an existing remote backend can be added with its own key, never the original project's key. Do not commit state, plans, credentials or `terraform.tfvars`.
5. Open `terraform output -raw public_form` and submit a made-up name and a reserved test number such as `+1 202 555 0100`. Use `terraform output -raw private_viewer` for staff. The login page is visible; the data and analytics endpoints reject requests without a valid access token and data-team group membership.

### Run from Windows PowerShell

Use a new directory and your personal sandbox AWS CLI profile. A sign-in to the AWS web console does not authenticate the CLI. If you use IAM Identity Center, sign in to your configured profile with `aws sso login --profile YOUR_SANDBOX_PROFILE`, then set `$env:AWS_PROFILE` to that profile in this PowerShell session. Do not paste access keys into chat or save them in this repository.

```powershell
git clone https://github.com/Abubakir1992/aws-rds-mysql-data-team-demo.git
Set-Location aws-rds-mysql-data-team-demo
aws sts get-caller-identity --query Account --output text
Copy-Item terraform.tfvars.example terraform.tfvars
notepad terraform.tfvars
terraform init
terraform validate
terraform plan -out=apply.tfplan
terraform apply apply.tfplan
```

Enter the verified account ID and a new project prefix in `terraform.tfvars` **before** proceeding past Notepad. Review the saved plan before applying. Destroy only from the same folder and state, after verifying the destroy plan below.

### Optional: use `abubakir-data.com` for this demo only

The default AWS URL works without any DNS setup. A custom domain is disabled until you explicitly set `custom_domain` in your **local** sandbox variables. To use the apex, confirm you own the domain and select its existing **public** Route 53 hosted zone in this same AWS account. Check that the zone's four nameservers match the current delegation and that the apex A record and ACM validation CNAME are not managed by another project. Don't create a second hosted zone. For a missing or mismatched zone, stop before applying.

```powershell
aws route53 get-hosted-zone --id YOUR_PUBLIC_ZONE_ID --query "{Name:HostedZone.Name,Private:HostedZone.Config.PrivateZone,Nameservers:DelegationSet.NameServers}"
Resolve-DnsName -Name abubakir-data.com -Type NS
```

In the same sandbox's `terraform.tfvars`:

```hcl
custom_domain = {
  hostname = "abubakir-data.com"
  zone_id  = "ZREPLACEWITHYOURPUBLICZONEID"
}
```

Review the complete Terraform plan before applying. It requests a DNS-validated public ACM certificate in the demo API's region, creates its validation CNAME, maps the HTTPS hostname to the existing HTTP API stage, then creates a Route 53 alias A record. It will not overwrite an existing unmanaged alias or validation record. If a record already exists, inspect its ownership instead of changing `allow_overwrite`. Browser login and logout work on both the custom and default API hosts; both use the same Cognito authorization rules. Verify front page HTTP 200, protected API HTTP 401 without a token, a fictional submission, and a controlled staff sign-in. Removing the option in the same state removes only demo-owned DNS/mapping/certificate resources, not domain registration or the public hosted zone. The GitHub sandbox workflow leaves this option off.

[Regional API Gateway custom domains and DNS instructions](https://docs.aws.amazon.com/apigateway/latest/developerguide/apigateway-regional-api-custom-domain-create.html).

### See demo spending without email

Optional: set `enable_demo_budget = true` and choose `demo_budget_usd` after you have activated the `Project` **cost allocation** tag in AWS Billing. This project does not activate account-level tags or change payment settings. The budget has no subscribers or actions, and tag/billing data can lag. It is a dashboard threshold, not a hard cap or a real-time stop. Check AWS Billing → Budgets instead of expecting email.

### Add one demo staff login without sending email

In the same account and primary region, use Linux, macOS, or WSL to set up a Cognito user with a password chosen privately. The helper uses `AdminCreateUser` with message delivery suppressed, `AdminSetUserPassword` with a permanent password, and adds the user to the `data-team` group. It requires Python 3 and the AWS CLI. It checks the account before making changes; it doesn't store or echo the password. A TOTP factor can be configured through Cognito if desired. No staff user or password is managed in Terraform.

```sh
python scripts/create_staff.py demo-staff --region us-east-1 --account YOUR_12_DIGIT_ACCOUNT
```

### Verify logs and analytics

- **CloudWatch:** open the dashboard named by `terraform output -raw dashboard_name` in the primary region. Alarms have no outbound actions. The data-host EC2 status alarm lives in the data region. Open Logs Insights for the saved API error/latency and per-team host searches. The client reports application errors without logging names, phones, tokens or request bodies.
- **EC2:** from the appropriate region open Systems Manager → Session Manager for the corresponding instance. Run `lsblk`, `findmnt /mnt/team-ebs`, `findmnt /mnt/team-efs`, and `cat /var/log/team-storage.log`. To test a log, append a fixed demo marker (no customer data) with `printf 'demo-log-pipeline-check\\n' | sudo tee -a /var/log/team-app/application.log`. Logs record configured events, not every keystroke or application automatically.
- **Future apps:** send each app to its host's `/var/log/team-app/application.log`, or give it its own CloudWatch log group and add that group to the matching team's subscription and reader policy. Don't send request bodies or access tokens. Audit logs and CloudTrail can contain AWS identifiers and OS event metadata; restrict their reader policies.
- **S3:** `terraform output -json log_buckets`. Team logs are under `cloudwatch/`; AWS sends compressed CloudWatch JSON envelopes that Firehose batches. Download deliberately chosen demo log objects only. Use `python scripts/read_archive.py path-to-object` to turn concatenated gzip members/JSON envelopes into one JSON event per line. Keep CloudTrail's `AWSLogs/<account>/CloudTrail/` separate. Firehose buffering and CloudTrail delivery aren't instantaneous. Reader policies are created but **not attached** to any principals.
- **Data analytics:** signing in as the authorized demo user shows recent records (50 per page), total submissions, and 14 UTC-day counts including zero-count days. Sign in as a user outside the group and verify the browser receives a forbidden response. This is not a BI platform and does not use addresses or location data.

### Destroy safely

**The default demo setting permanently deletes the lab's database, EBS/EFS contents, and log archives.** Never enter real customer data. Back up any demo artifacts you want to keep before cleanup.

```sh
terraform plan -destroy -out=destroy.tfplan
terraform apply destroy.tfplan
```

You may use `terraform destroy` after reviewing its prompt. Look for Lambda VPC ENI cleanup on destroy; AWS may take several minutes. If interrupted, use the **same state**, run another destroy plan, and retry once AWS attachments are released. Do not delete state to hide residual resources. A retention-protected run intentionally will not destroy while its DB is protected; remove protection only as a deliberate, separate change after backups. If you attached the generated IAM policies to existing roles, detach them before destroying. In a production account manage compliance/audit retention independently of app destroy.

## GitHub Actions delivery

[Run the sandbox workflow](docs/github-sandbox-delivery.md) to check, plan, deploy or destroy an isolated personal demo with GitHub OIDC. A merge runs checks only. Live jobs require manual dispatch, private remote state, and a separately configured sandbox environment and AWS role.

## Tests

```sh
bash scripts/check.sh
# Optional: performs only read-only AWS checks, no resource creation:
python scripts/preflight.py --region us-east-1 --data-region us-west-2 --account YOUR_12_DIGIT_ACCOUNT
```

The GitHub workflow runs lint/validation, provider-mocked tests, and app tests with **no AWS authentication**. A mocked apply/destroy does not prove AWS works. For a live smoke test, deploy to a sandbox, verify fictional submission, authorized retrieval and CloudWatch/S3 delivery, then destroy. Repeat only if needed; do not use a production state. Service quotas, org policies, available instance combinations, and asynchronous cleanup can still affect a live run.

## Sources

- [Amazon RDS supported instance classes](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Concepts.DBInstanceClass.Support.html) and [RDS trust store](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.SSL.html).
- [CloudTrail S3 bucket policy requirements](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/create-s3-bucket-policy-for-cloudtrail.html).
- PyMySQL 1.1.2 is included for reproducible Lambda packaging; its license is in `app/pymysql-1.1.2.dist-info`. The public Amazon RDS CA certificate bundle is not a secret.

For S3-hosted UI assets, endpoint verification, and upstream image credits, see [Data Team images](docs/ui-images.md).

Fresh sandboxes can optionally use pre-existing regional KMS copies; see [customer-managed encryption](docs/customer-kms.md). Do not turn it on in the live state as an ordinary update.
