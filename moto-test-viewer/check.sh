#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
export AWS_EC2_METADATA_DISABLED=true PYTHONDONTWRITEBYTECODE=1
terraform fmt -check -recursive
terraform init -backend=false -input=false
terraform validate
terraform test
python3 -m unittest discover -s tests -p 'test_*.py' -v
node --test tests/viewer.test.mjs
bash -n bootstrap.sh.tftpl
