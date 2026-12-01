#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
if command -v dpkg >/dev/null 2>&1; then
  dpkg --compare-versions '1.148.0-1~bootstrap' lt '1.148.0-1' || {
    echo 'ERROR: bootstrap package version must permit a normal release upgrade' >&2
    exit 1
  }
fi
mkdir -p "$TMP/stage/lib/vscode-server-bionic/runtime/bin" "$TMP/stage/lib/vscode-server-bionic/server/out"
printf '#!/bin/sh\nexit 0\n' > "$TMP/stage/lib/vscode-server-bionic/runtime/bin/node"
chmod +x "$TMP/stage/lib/vscode-server-bionic/runtime/bin/node"
printf '{}' > "$TMP/stage/lib/vscode-server-bionic/server/product.json"
ln -s ../runtime/bin/node "$TMP/stage/lib/vscode-server-bionic/server/node"
cp "$ROOT/runtime/platform-linux-quiet.cjs" "$TMP/stage/lib/vscode-server-bionic/runtime/platform-linux-quiet.cjs"
cp "$ROOT/runtime/bionic-watcher-fallback.cjs" "$TMP/stage/lib/vscode-server-bionic/runtime/bionic-watcher-fallback.cjs"
printf '{}' > "$TMP/stage/lib/vscode-server-bionic/server/out/server-main.js"

# Release mode must reject the manifest's pending output hashes before packaging.
if ADDON_HASH_MODE=release PACKAGE_VERSION=1.148.0-1 STAGE_ROOT="$TMP/stage" OUT_DIR="$TMP/release-out" bash "$ROOT/packaging/build-deb.sh" >"$TMP/release.log" 2>&1; then
  echo 'ERROR: release mode accepted pending addon hashes' >&2
  exit 1
fi
grep -q 'release packaging requires all addon output hashes to be pinned' "$TMP/release.log" || {
  cat "$TMP/release.log" >&2
  echo 'ERROR: release mode failed for an unexpected reason' >&2
  exit 1
}

# Bootstrap mode may inspect pending hashes, but must still reject an incomplete staged payload.
if ADDON_HASH_MODE=bootstrap PACKAGE_VERSION=1.148.0-1~bootstrap STAGE_ROOT="$TMP/stage" OUT_DIR="$TMP/bootstrap-out" bash "$ROOT/packaging/build-deb.sh" >"$TMP/bootstrap.log" 2>&1; then
  echo 'ERROR: incomplete stage unexpectedly produced a package' >&2
  exit 1
fi
grep -q 'Node SHA-256 mismatch:' "$TMP/bootstrap.log" || {
  cat "$TMP/bootstrap.log" >&2
  echo 'ERROR: bootstrap mode failed for an unexpected reason' >&2
  exit 1
}
[[ ! -e "$TMP/release-out/vscode-server-bionic_1.148.0-1_aarch64.deb" ]]
[[ ! -e "$TMP/bootstrap-out/vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb" ]]
printf '%s\n' 'PASS: release rejects pending hashes; bootstrap still rejects incomplete payloads'
