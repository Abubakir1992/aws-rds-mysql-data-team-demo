#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
SCHEMA="CREATE TABLE IF NOT EXISTS leads (id char(36) CHARACTER SET ascii COLLATE ascii_bin PRIMARY KEY,name varchar(100) NOT NULL,phone varchar(16) NOT NULL,created_at timestamp(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),KEY leads_created_at_idx (created_at DESC,id DESC)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4"
event=$(cat)
respond() {
  local code=$1 body=$2 mime=${3:-application/json} cache=${4:-no-store} csp="default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self' *.amazoncognito.com; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
  if [[ "$mime" == image/svg+xml ]]; then csp="default-src 'none'; sandbox"; fi
  json --argjson code "$code" --arg body "$body" --arg mime "$mime" --arg cache "$cache" --arg csp "$csp" '{statusCode:$code,headers:{"Content-Type":$mime,"Cache-Control":$cache,"X-Content-Type-Options":"nosniff","Referrer-Policy":"no-referrer","Content-Security-Policy":$csp},body:$body}'
}
metric() { json --arg event "$1" --arg result "$2" '{event:$event,result:$result}' >&2; }
bad_input() { metric submission invalid; respond 400 '{"error":"Use a fictional name and a demo number such as +1 202 555 0100."}'; }
case "${1:-}" in
 intake)
  if ! raw=$(jq -er '(.body // "") | strings | select(utf8bytelength<=4096)' <<<"$event"); then respond 413 '{"error":"Request too large"}'; exit; fi
  if [[ "$(jq -r .isBase64Encoded <<<"$event")" == true ]]; then
    if ! raw=$(printf '%s' "$raw" | base64 -d 2>/dev/null); then bad_input; exit; fi
  fi
  if ! lead=$(jq -ce 'select(type=="object")|def clean($n):select(type=="string" and (explode|all(.>=32)))|gsub("^\\s+|\\s+$";"")|select(length>0 and length<=$n); {name:(.name|clean(100)),phone:(.phone|clean(30))}' <<<"$raw" 2>/dev/null); then bad_input; exit; fi
  name=$(jq -r .name <<<"$lead"); phone=$(jq -r .phone <<<"$lead"); digits=${phone//[^0-9]/}
  if ! [[ "$phone" =~ ^\+?[0-9()\ .-]{7,30}$ ]]; then bad_input; exit; fi
  if [[ ${#digits} == 11 && "$digits" == 1* ]]; then digits=${digits:1}; fi
  if ! [[ "$digits" =~ ^[2-9][0-9]{2}55501[0-9]{2}$ ]]; then bad_input; exit; fi
  id=$(cat /proc/sys/kernel/random/uuid)
  if db "INSERT INTO leads (id,name,phone) VALUES ($(hex_sql "$id"),$(hex_sql "$name"),$(hex_sql "+1$digits"));" >/dev/null; then metric submission stored; respond 201 '{"ok":true}'; else metric submission database_unavailable; respond 503 '{"error":"Storage temporarily unavailable. Try again shortly."}'; fi
  ;;
 viewer)
  claims=$(jq -c '.requestContext.authorizer.jwt.claims // {}' <<<"$event")
  if ! jq -e '.token_use=="access"' <<<"$claims" >/dev/null || ! jq -c '."cognito:groups"' <<<"$claims" | has_group data-team; then metric data_access forbidden; respond 403 '{"error":"Data-team membership required."}'; exit; fi
  if [[ "$(jq -r .routeKey <<<"$event")" == 'GET /api/analytics' ]]; then
    if stats=$(db "SELECT JSON_OBJECT('total',COUNT(*)) FROM leads; WITH RECURSIVE days(day) AS (SELECT UTC_DATE()-INTERVAL 13 DAY UNION ALL SELECT day+INTERVAL 1 DAY FROM days WHERE day<UTC_DATE()) SELECT JSON_OBJECT('day',CAST(days.day AS CHAR),'count',COUNT(l.id)) FROM days LEFT JOIN leads l ON l.created_at>=days.day AND l.created_at<days.day+INTERVAL 1 DAY GROUP BY days.day ORDER BY days.day;" | jq -cs '{total:.[0].total,days:.[1:]}'); then
      metric analytics read; respond 200 "$stats"; exit
    fi
  else
    clause=''
    if ! cursor=$(jq -er '(.queryStringParameters.before // "")|strings' <<<"$event"); then respond 400 '{"error":"Invalid page cursor."}'; exit; fi
    if [[ -n "$cursor" ]]; then
      stamp=${cursor%%|*}; id=${cursor#*|}
      if ! valid_uuid "$id" || ! [[ "$stamp" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?(Z|[+-][0-9]{2}:[0-9]{2})$ ]] || ! utc=$(date -u -d "$stamp" '+%Y-%m-%d %H:%M:%S.%6N' 2>/dev/null); then respond 400 '{"error":"Invalid page cursor."}'; exit; fi
      clause="WHERE (created_at,id) < ($(hex_sql "$utc"),$(hex_sql "$id"))"
    fi
    if rows=$(db "SELECT JSON_OBJECT('id',id,'name',name,'phone',phone,'created_at',CONCAT(DATE_FORMAT(created_at,'%Y-%m-%dT%H:%i:%s.%f'),'+00:00')) FROM leads $clause ORDER BY created_at DESC,id DESC LIMIT 51;" | jq -cs '.'); then
      metric data_access read; respond 200 "$(jq -c '{leads:.[0:50],next:(if length>50 then (.[49].created_at+"|"+.[49].id) else null end)}' <<<"$rows")"; exit
    fi
  fi
  metric data_access database_unavailable; respond 503 '{"error":"Storage temporarily unavailable."}'
  ;;
 web)
  path=$(jq -r .rawPath <<<"$event")
  case "$path" in
    /config) respond 200 "$(json --arg login "$LOGIN_URL" --arg clientId "$CLIENT_ID" '{login:$login,clientId:$clientId}')" ;;
    /images/database.svg|/images/chart-column.svg)
      tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
      if aws_signed "$IMAGE_REGION" s3 --max-filesize 16384 -o "$tmp" "https://$IMAGE_BUCKET.s3.$IMAGE_REGION.amazonaws.com/ui/${path##*/}" 2>/dev/null && [[ $(wc -c <"$tmp") -le 16384 ]] && iconv -f UTF-8 -t UTF-8 "$tmp" >/dev/null 2>&1; then
        respond 200 "$(cat "$tmp")" image/svg+xml 'public, max-age=300'
      else metric image failed; respond 502 '{"error":"Image unavailable"}'; fi ;;
    /) respond 200 "$(cat "$ROOT/index.html")" 'text/html; charset=utf-8' ;;
    /data) respond 200 "$(cat "$ROOT/data.html")" 'text/html; charset=utf-8' ;;
    /app.js) respond 200 "$(cat "$ROOT/app.js")" 'text/javascript; charset=utf-8' ;;
    /style.css) respond 200 "$(cat "$ROOT/style.css")" 'text/css; charset=utf-8' ;;
    *) respond 404 '{"error":"Not found"}' ;;
  esac ;;
 *) respond 404 '{"error":"Not found"}' ;;
esac
