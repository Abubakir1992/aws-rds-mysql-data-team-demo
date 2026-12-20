#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export AWS_EC2_METADATA_DISABLED=true
export PYTHONDONTWRITEBYTECODE=1
bash scripts/build-bash-lambda.sh app build/bash-lambda
terraform fmt -check -recursive
terraform init -backend=false -input=false
terraform validate
terraform test
python3 -m unittest discover -s tests -v
node --check app/app.js
bash -n ec2.sh.tftpl
