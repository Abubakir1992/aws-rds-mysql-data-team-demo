#!/usr/bin/env bash
# Sourced by the Bash handlers. Never enable xtrace: requests and credentials are private.
set -euo pipefail
export LC_ALL=C.UTF-8
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PATH="$ROOT/bin:$PATH"
export LD_LIBRARY_PATH="$ROOT/lib:${LD_LIBRARY_PATH:-}"
json() { jq -cn "$@"; }
hex_sql() {
  # Every untrusted value is represented as hex bytes, never SQL syntax.
  printf "CONVERT(X'%s' USING utf8mb4)" "$(printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n')"
}
aws_signed() {
  local region=$1 service=$2; shift 2
  curl --silent --show-error --fail --connect-timeout 3 --max-time 7 \
    --aws-sigv4 "aws:amz:$region:$service" \
    --user "${AWS_ACCESS_KEY_ID:?}:${AWS_SECRET_ACCESS_KEY:?}" \
    -H "X-Amz-Security-Token: ${AWS_SESSION_TOKEN:?}" "$@"
}
db() {
  local secret profile username password sql=$1 region=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
  secret=$(aws_signed "$region" secretsmanager \
    -H 'Content-Type: application/x-amz-json-1.1' \
    -H 'X-Amz-Target: secretsmanager.GetSecretValue' \
    --data "$(json --arg id "$SECRET_ARN" '{SecretId:$id}')" \
    "https://secretsmanager.$region.amazonaws.com/" 2>/dev/null) || return 1
  profile=$(jq -er '.SecretString | fromjson' <<<"$secret") || return 1
  username=$(jq -er '.username | strings' <<<"$profile") || return 1
  password=$(jq -er '.password | strings' <<<"$profile") || return 1
  MYSQL_PWD="$password" timeout 9 mariadb --no-defaults --protocol=TCP \
    --host="$DB_HOST" --user="$username" --database="${DATABASE:-${DB_NAME:-}}" \
    --ssl-ca="$ROOT/rds-ca-bundle.pem" --ssl-verify-server-cert \
    --connect-timeout=4 --default-character-set=utf8mb4 --batch --raw --skip-column-names \
    --plugin-dir="$ROOT/plugins" 2>/dev/null <<<"SET SESSION time_zone = '+00:00'; $SCHEMA; $sql"
}
valid_uuid() { [[ "$1" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; }
has_group() {
  jq -e --arg group "$1" '
    (. // []) |
    if type=="array" then .
    elif type=="string" then
      . as $raw | (try fromjson catch null) as $parsed |
      if ($parsed|type)=="array" then $parsed
      elif startswith("[") and endswith("]") then
        .[1:-1] | split(",") | map(gsub("^\\s+|\\s+$";""))
      else [$raw] end
    else [] end | index($group)!=null' >/dev/null
}
