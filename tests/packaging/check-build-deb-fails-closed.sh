#!/usr/bin/env bash
# The fail-closed behaviour of the packaging stage is tested against a copy of
# the repository whose manifests are in the pre-release state: every addon
# output hash pending and release_ready false. The test therefore holds
# before the release gates are closed and after they are closed, and it does
# not weaken the guarantee that a release build refuses an incomplete or
# unpinned manifest.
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

# A repository copy whose manifests describe the pre-release state.
FAKE="$TMP/repo"
mkdir -p "$FAKE"
for directory in ci dependencies packaging tools runtime .github; do
  cp -a "$ROOT/$directory" "$FAKE/$directory"
done
python3 - "$FAKE" <<'PY'
import json, pathlib, sys

fake = pathlib.Path(sys.argv[1])

addons_path = fake / 'runtime/manifest/addons.json'
document = json.loads(addons_path.read_text())
for addon in document['addons']:
    addon['sha256'] = None
    addon['status'] = 'output-hash-pending-first-CI-build'
addons_path.write_text(json.dumps(document, indent=2) + '\n')

policy_path = fake / 'runtime/manifest/native-artifacts.json'
policy = json.loads(policy_path.read_text())
policy['release_ready'] = False
policy['release_gate']['required_evidence']['native_addon_output_hashes_pinned'] = False
policy['release_gate'].pop('release_ready', None)
policy_path.write_text(json.dumps(policy, indent=2) + '\n')
PY

# A staged payload that is complete enough to reach the digest checks.
mkdir -p "$TMP/stage/lib/vscode-server-bionic/runtime/bin" "$TMP/stage/lib/vscode-server-bionic/server/out"
printf '#!/bin/sh\nexit 0\n' > "$TMP/stage/lib/vscode-server-bionic/runtime/bin/node"
chmod +x "$TMP/stage/lib/vscode-server-bionic/runtime/bin/node"
printf '{}' > "$TMP/stage/lib/vscode-server-bionic/server/product.json"
ln -s ../runtime/bin/node "$TMP/stage/lib/vscode-server-bionic/server/node"
cp "$ROOT/runtime/platform-linux-quiet.cjs" "$TMP/stage/lib/vscode-server-bionic/runtime/platform-linux-quiet.cjs"
cp "$ROOT/runtime/bionic-watcher-fallback.cjs" "$TMP/stage/lib/vscode-server-bionic/runtime/bionic-watcher-fallback.cjs"
printf '{}' > "$TMP/stage/lib/vscode-server-bionic/server/out/server-main.js"

# Release mode must reject the manifest's pending output hashes before packaging.
if ADDON_HASH_MODE=release PACKAGE_VERSION=1.148.0-1 STAGE_ROOT="$TMP/stage" OUT_DIR="$TMP/release-out" bash "$FAKE/packaging/build-deb.sh" >"$TMP/release.log" 2>&1; then
  echo 'ERROR: release mode accepted pending addon hashes' >&2
  exit 1
fi
grep -q 'release packaging requires all addon output hashes to be pinned' "$TMP/release.log" || {
  cat "$TMP/release.log" >&2
  echo 'ERROR: release mode failed for an unexpected reason' >&2
  exit 1
}

# Bootstrap mode may inspect pending hashes, but must still reject an incomplete staged payload.
if ADDON_HASH_MODE=bootstrap PACKAGE_VERSION=1.148.0-1~bootstrap STAGE_ROOT="$TMP/stage" OUT_DIR="$TMP/bootstrap-out" bash "$FAKE/packaging/build-deb.sh" >"$TMP/bootstrap.log" 2>&1; then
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
