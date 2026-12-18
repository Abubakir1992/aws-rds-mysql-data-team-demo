# Verification status

- Local: app tests, JavaScript and Bash syntax, Terraform formatting, HCL parsing and infrastructure structure assertions.
- Provider-aware validation and mocked lifecycle: the cloud sandbox denies the Unix sockets Terraform needs to start its signed providers. The project includes a GitHub Actions matrix, but its runs for this separate repo are not confirmed here. Run the workflow or `bash scripts/check.sh` in an environment that supports Terraform provider plugins.
- Live AWS apply, mount, sign-in, log delivery, and destroy: not run. Use the sandbox procedure in the README. Mock lifecycle tests do not validate AWS quotas, cost approval or actual infrastructure cleanup.
