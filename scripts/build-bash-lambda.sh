#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
src=$1
dest=$2
[[ "$dest" == "build/bash-lambda" && "$src" == "app" ]] || { echo "Unexpected source or output directory" >&2; exit 1; }
mkdir -p "$dest"
dest=$(realpath "$dest")
src=$(realpath "$src")
# Build compatible x86_64 dependencies in Amazon Linux 2023, not the host OS.
docker run --rm --platform linux/amd64 -v "$src:/source:ro" -v "$dest:/out" amazonlinux:2023 bash -euc '
  dnf install -y mariadb105 jq gawk glibc-common findutils >/dev/null
  find /out -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
  mkdir -p /out/{bin,lib,plugins}
  cp /source/{bootstrap,handler.sh,common.sh} /out/
  chmod 755 /out/bootstrap /out/handler.sh
  for cmd in mariadb jq curl awk date od tr timeout iconv cat wc mktemp rm base64; do
    binary=$(command -v "$cmd")
    [[ -x "$binary" ]]
    cp -L "$binary" "/out/bin/$cmd"
    ldd "$binary" | while read -r name arrow lib rest; do
      [[ "$arrow" == "=>" && "$lib" == /* ]] || continue
      case "$lib" in */libc.so.*|*/libm.so.*|*/libpthread.so.*|*/libdl.so.*|*/librt.so.*) continue;; esac
      cp -L "$lib" /out/lib/
    done
  done
  for dir in /usr/lib64/mariadb/plugin /usr/lib64/mysql/plugin; do
    if [[ -d "$dir" ]]; then cp -L "$dir"/*.so /out/plugins/; fi
  done
  for p in /out/plugins/*.so; do
    [[ -e "$p" ]] || continue
    ldd "$p" | while read -r name arrow lib rest; do
      [[ "$arrow" == "=>" && "$lib" == /* ]] || continue
      case "$lib" in */libc.so.*|*/libm.so.*|*/libpthread.so.*|*/libdl.so.*|*/librt.so.*) continue;; esac
      cp -L "$lib" /out/lib/
    done
  done
  for file in index.html data.html app.js style.css; do
    if [[ -f "/source/$file" ]]; then cp "/source/$file" /out/; fi
  done
  if [[ -f /source/rds-ca-bundle.crt ]]; then
    cp /source/rds-ca-bundle.crt /out/rds-ca-bundle.pem
  else
    curl -fsS https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem -o /out/rds-ca-bundle.pem
  fi
  grep -q "BEGIN CERTIFICATE" /out/rds-ca-bundle.pem
  LD_LIBRARY_PATH=/out/lib /out/bin/mariadb --version
  LD_LIBRARY_PATH=/out/lib /out/bin/jq --version
  LD_LIBRARY_PATH=/out/lib /out/bin/curl --help all | grep -- --aws-sigv4 >/dev/null
  chown -R '"$(id -u):$(id -g)"' /out
'

[[ $(du -sb "$dest" | cut -f1) -lt 262144000 ]] || { echo "Lambda package exceeds 250 MiB uncompressed" >&2; exit 1; }
