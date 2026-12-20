# Bash Lambda migration

The Lambda runs on the Amazon Linux 2023 custom runtime (`provided.al2023`). The executable `app/bootstrap` polls the Lambda Runtime API and sends the proxy response or an invocation error. `handler.sh` handles application routing and `common.sh` provides JSON, AWS SigV4, and MySQL helpers.

The ZIP keeps the existing Terraform Lambda resource addresses, names, API Gateway integrations, IAM roles, Cognito configuration, database, KMS settings, and deployment approval gates. Python implementation and its tests remain as a rollback reference; they are not included in the new ZIP.

## Local checks (Linux or WSL with Docker and jq)

```bash
bash -n app/bootstrap
bash -n app/common.sh
bash -n app/handler.sh
python3 -m unittest discover -s tests -p test_bash_lambda.py -v
bash scripts/build-bash-lambda.sh app build/bash-lambda
```

The package build installs Linux-compatible MariaDB client, jq and curl plus required libraries inside an x86_64 Amazon Linux 2023 container. No AWS account is needed to build or run the offline tests.

The tests mock the Secrets Manager API and database client. They check authorization, input validation, SQL hex encoding, pagination, error contracts, and project-specific routes. Before any production deployment, verify the package build and Terraform validation in CI, then test a deliberately isolated sandbox with Cognito, RDS TLS, Secrets Manager, and all API routes. Inspect the Terraform plan for unexpected replacement or deletion. Do not approve a deployment or cutover merely because mocked tests pass.

The Bash runtime uses the existing role credentials, TLS verification for RDS, and hex-encoded SQL values. The database engine still manages concurrent CREATE TABLE IF NOT EXISTS statements. CloudWatch logs contain operation and outcome labels, not request bodies.

No infrastructure apply or destroy is part of the migration.
