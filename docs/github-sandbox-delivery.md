# GitHub Actions: isolated data-demo sandbox

**Two pipelines, deliberately separate.** Pull requests and pushes run credential-free Terraform and application checks. The sandbox delivery workflow also tests its credential-free gate on workflow changes. A merge runs checks; it never starts, changes, or deletes AWS infrastructure.

## One-time setup (personal sandbox only)

The delivery workflow is inert without this setup. Do not connect a production or employer AWS account. Use the dedicated project prefix `gha-data-demo` in this workflow only; use a different prefix and its own state for local runs.

1. Create or select a **dedicated private** Terraform state bucket in `us-east-1` in the intended account, separate from Motohaus and the app's three log buckets. Enable bucket versioning, encryption, and all four S3 Block Public Access controls. The workflow uses the fixed key `github-sandbox/gha-data-demo/terraform.tfstate` and its `.tflock` file. Run state bootstrap outside this workflow and never commit or upload state snapshots or saved plan files.
2. In the repo's Settings → Environments, create `data-demo-sandbox`. Set its deployment branch restriction to `main` only. Configure a required reviewer where available and disable bypass by admins if practical. Protect `main` and require the normal demo CI to pass. **The workflow definition does not enforce reviewer rules by itself.** Restrict who can write changes to workflows; anyone who can change the trusted workflow can change what the AWS role does.
3. Configure the [GitHub OIDC provider and trust](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws) in AWS and make a dedicated role. Set the role session maximum to at least two hours (the workflow requests 90 minutes for AWS provisioning and cleanup). Do not create static access keys. Use exact audience and subject conditions; don't use a wildcard to trust forks or other repos.

```json
{
  "StringEquals": {
    "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
    "token.actions.githubusercontent.com:sub": "repo:Abubakir1992/aws-rds-mysql-data-team-demo:environment:data-demo-sandbox"
  }
}
```

The role must have the necessary demo provisioning permissions constrained to their intended project/account resources and regions where the AWS APIs support those conditions. In particular, constrain `iam:PassRole` and IAM provisioning to the demo's roles. For the backend, scope `s3:ListBucket` to the state prefix, permit `s3:GetBucketVersioning` and `s3:GetBucketPublicAccessBlock` on that private bucket, grant `s3:GetObject`/`s3:PutObject` for the exact state object and `s3:GetObject`/`s3:PutObject`/`s3:DeleteObject` for the lock object. See [Terraform S3 state and locking](https://developer.hashicorp.com/terraform/language/backend/s3). This workflow does not install AWS permissions, GitHub environments, or branch protection. Do not use a broad administrator role as a shortcut.

4. Add these three **environment secrets**, not repository values: `DEMO_AWS_ACCOUNT_ID`, `DEMO_AWS_ROLE_ARN`, and `DEMO_TF_STATE_BUCKET`. Values never belong in issues, workflow logs, Git commits, or a public artifact.

## Walk through a sandbox delivery

Actions → **Data demo sandbox delivery** → **Run workflow**, branch `main`:

- **check** (default): format and validate Terraform, run mocked infrastructure tests and app tests, and stop. This option requests no AWS credential and creates no AWS resources.
- **plan**: after the configured environment gate, exchange GitHub OIDC for temporary AWS credentials, confirm AWS identity and the private versioned S3 backend, and print only aggregate creation/update/deletion counts. The backend briefly acquires a lock. No app resource is changed.
- **deploy**: explicitly enter `DEPLOY gha-data-demo`. The job creates a fresh plan and refuses it if any managed resource will be updated, replaced or deleted. Only the same checked plan can apply. This is a disposable demo, not a production update pipeline. It incurs charges while infrastructure is up and creates a separate CloudTrail trail. Use fictional records only. The optional demo budget is disabled; never treat an estimate as a hard cap.
- **destroy**: explicitly enter `DESTROY gha-data-demo`. This job creates and validates a fresh destroy plan, applies that plan only, and checks that state is empty. It permanently deletes the demo data and archives. It does not delete the private state bucket, modify the other demo, or change payment settings.

The workflow serializes sandbox operations and uses S3 state locking. It places a Terraform ownership marker in its own state. It rejects any nonempty state without the exact marker for the intended account, fixed project name, and sandbox key. The credential-free tests cover create-only, mixed and replacement plans, foreign state, and owned destruction. Never import local or Motohaus state into this sandbox key. Do not delete or reinitialize the remote state to clear a failure. An interrupted run can leave resources: re-run destroy with the same configuration after investigating permissions or asynchronous cleanup. Don't assume resources are gone on a failed, canceled, or timed-out job. If the current code can no longer read the state, recover with the deployment commit and the identical backend settings in a controlled terminal. The public run reports counts and errors without publishing state, saved plans, database outputs, or raw Terraform logs. For the detailed plan and errors, use a trusted terminal with the same backend and AWS account as a reader.

A successful credential-free check verifies the GitHub Actions test path. It does not verify the live OIDC configuration, the AWS environment, or the cloud provisioning workflow. Connect and use the sandbox workflow only after reviewing the IAM setup and expected cost.
