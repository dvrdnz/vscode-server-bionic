#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/stage/lib/vscode-server-bionic/runtime/bin" "$TMP/stage/lib/vscode-server-bionic/server/out"
printf '#!/bin/sh\nexit 0\n' > "$TMP/stage/lib/vscode-server-bionic/runtime/bin/node"
chmod +x "$TMP/stage/lib/vscode-server-bionic/runtime/bin/node"
printf '{}' > "$TMP/stage/lib/vscode-server-bionic/server/product.json"
ln -s ../runtime/bin/node "$TMP/stage/lib/vscode-server-bionic/server/node"
cp "$ROOT/runtime/platform-linux-quiet.cjs" "$TMP/stage/lib/vscode-server-bionic/runtime/platform-linux-quiet.cjs"
printf '{}' > "$TMP/stage/lib/vscode-server-bionic/server/out/server-main.js"
if PACKAGE_VERSION=1.148.0-1 STAGE_ROOT="$TMP/stage" OUT_DIR="$TMP/out" bash "$ROOT/packaging/build-deb.sh" >"$TMP/log" 2>&1; then
  echo 'ERROR: incomplete stage unexpectedly produced a package' >&2
  exit 1
fi
if grep -q 'Missing addon:' "$TMP/log" || grep -q 'SHA-256 mismatch' "$TMP/log"; then
  echo 'PASS: incomplete/mismatched payload rejected before dpkg-deb'
else
  cat "$TMP/log" >&2
  echo 'ERROR: build failed for an unexpected reason' >&2
  exit 1
fi
[[ ! -e "$TMP/out/vscode-server-bionic_1.148.0-1_aarch64.deb" ]]
