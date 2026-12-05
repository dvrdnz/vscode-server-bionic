#!/usr/bin/env bash
# Verify candidate/release mode gates against a two-release staging fixture.
# Both server trees must be present and share one runtime and one set of addon
# build outputs. The deliberately mismatched Node fixture is reached only
# after the release-mode checks, proving the mode gate is evaluated first.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

BUNDLE_VERSION="$(python3 "$ROOT/ci/server_release_catalog.py" --bundle-version)"
if command -v dpkg >/dev/null 2>&1; then
  dpkg --compare-versions "${BUNDLE_VERSION}-1~candidate" lt "${BUNDLE_VERSION}-1~candidate2" || {
    echo 'ERROR: candidate upgrade-test package must sort above candidate' >&2; exit 1;
  }
  dpkg --compare-versions "${BUNDLE_VERSION}-1~candidate2" lt "${BUNDLE_VERSION}-1" || {
    echo 'ERROR: candidate upgrade-test package must sort below release' >&2; exit 1;
  }
fi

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
for policy_path in (
    fake / 'runtime/manifest/native-artifacts.json',
    fake / 'runtime/manifest/releases/1.149.0/native-artifacts.json',
):
    policy = json.loads(policy_path.read_text())
    policy['release_ready'] = False
    policy['release_gate']['required_evidence']['native_addon_output_hashes_pinned'] = False
    policy['release_gate'].pop('release_ready', None)
    policy_path.write_text(json.dumps(policy, indent=2) + '\n')
PY

STAGE="$TMP/stage"
PAYLOAD="$STAGE/lib/vscode-server-bionic"
mkdir -p "$PAYLOAD/runtime/bin" "$PAYLOAD/runtime/lib" "$PAYLOAD/.vscode-server/bin" "$PAYLOAD/shared-addons"
printf '#!/bin/sh\nexit 0\n' > "$PAYLOAD/runtime/bin/node"
chmod 0755 "$PAYLOAD/runtime/bin/node"
cp "$ROOT/runtime/platform-linux-quiet.cjs" "$PAYLOAD/runtime/platform-linux-quiet.cjs"
cp "$ROOT/runtime/bionic-watcher-fallback.cjs" "$PAYLOAD/runtime/bionic-watcher-fallback.cjs"

python3 - "$FAKE" "$PAYLOAD" <<'PY'
import hashlib, json, pathlib, shutil, sys
root, payload = map(pathlib.Path, sys.argv[1:])
catalog = json.loads((root / 'runtime/manifest/server-releases.json').read_text())
addons = json.loads((root / 'runtime/manifest/addons.json').read_text())['addons']
for release in catalog['releases']:
    if release['manifest_status'] != 'complete':
        continue
    server = payload / '.vscode-server' / 'bin' / release['commit']
    server.mkdir(parents=True)
    (server / 'out').mkdir()
    (server / 'product.json').write_text(json.dumps({
        'version': release['version'], 'commit': release['commit']
    }))
    (server / 'package.json').write_text(json.dumps({
        'nativeBuild': {'runtime': 'node', 'target': '24.22.3'}
    }))
    (server / 'out/server-main.js').write_text('/* fixture */\n')
    (server / 'node').symlink_to('../../../runtime/bin/node')
    for addon in addons:
        rel = pathlib.PurePosixPath(addon['artifact'])
        shared = payload / 'shared-addons' / pathlib.Path(*rel.parts)
        installed = server / pathlib.Path(*rel.parts)
        shared.parent.mkdir(parents=True, exist_ok=True)
        installed.parent.mkdir(parents=True, exist_ok=True)
        content = ('fixture-bionic-addon:' + addon['name']).encode()
        shared.write_bytes(content)
        installed.write_bytes(content)
PY

run_expect_failure() {
  local name="$1" mode="$2" expected="$3" version="$4" repo="$5"
  local out="$TMP/out-$name" log="$TMP/$name.log"
  if ADDON_HASH_MODE="$mode" PACKAGE_VERSION="$version" STAGE_ROOT="$STAGE" OUT_DIR="$out" \
      bash "$repo/packaging/build-deb.sh" >"$log" 2>&1; then
    echo "ERROR: $name unexpectedly passed packaging preflight" >&2
    exit 1
  fi
  grep -q "$expected" "$log" || {
    cat "$log" >&2
    echo "ERROR: $name failed for an unexpected reason" >&2
    exit 1
  }
}

run_expect_failure release-pending release \
  'release packaging requires all addon hashes pinned and every release gate open' \
  "${BUNDLE_VERSION}-1" "$FAKE"
run_expect_failure candidate-pending candidate \
  'candidate packaging requires all addon hashes pinned and at least one release gate closed' \
  "${BUNDLE_VERSION}-1~candidate" "$FAKE"

# Pinned candidate: hashes equal the staged shared build output in both server
# trees, all addon hashes are pinned, and native release gates remain closed.
PINNED="$TMP/candidate-pinned-repo"
cp -a "$FAKE" "$PINNED"
python3 - "$PINNED" "$PAYLOAD" <<'PINNED'
import hashlib, json, pathlib, sys
repo, payload = map(pathlib.Path, sys.argv[1:])
path = repo / 'runtime/manifest/addons.json'
document = json.loads(path.read_text())
for addon in document['addons']:
    artifact = pathlib.PurePosixPath(addon['artifact'])
    built = payload / 'shared-addons' / pathlib.Path(*artifact.parts)
    addon['sha256'] = hashlib.sha256(built.read_bytes()).hexdigest()
    addon['status'] = 'output-hash-pinned'
path.write_text(json.dumps(document, indent=2) + '\n')
for policy_path in (
    repo / 'runtime/manifest/native-artifacts.json',
    repo / 'runtime/manifest/releases/1.149.0/native-artifacts.json',
):
    policy = json.loads(policy_path.read_text())
    policy['release_ready'] = False
    policy['release_gate']['required_evidence']['native_addon_output_hashes_pinned'] = True
    policy['release_gate'].pop('release_ready', None)
    policy_path.write_text(json.dumps(policy, indent=2) + '\n')
PINNED
run_expect_failure candidate-pinned candidate \
  'Node SHA-256 mismatch:' \
  "${BUNDLE_VERSION}-1~candidate" "$PINNED"

# Bootstrap may use pending hashes, but the incomplete Node artifact still
# blocks packaging after mode validation.
run_expect_failure bootstrap bootstrap \
  'Node SHA-256 mismatch:' \
  "${BUNDLE_VERSION}-1~bootstrap" "$FAKE"

printf '%s\n' 'PASS: release rejects pending hashes; candidate requires pinned shared addon outputs; closed gates remain candidates; bootstrap still rejects incomplete runtime payloads'
