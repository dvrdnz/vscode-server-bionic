#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SERVER="$TMP/server"
mkdir -p "$SERVER/extensions/copilot/dist" "$SERVER/bin"
cat > "$SERVER/extensions/copilot/package.json" <<'JSON'
{"publisher":"GitHub","name":"copilot-chat","version":"0.76.0","main":"./dist/extension","activationEvents":["onStartupFinished"]}
JSON
printf 'extension payload\n' > "$SERVER/extensions/copilot/dist/extension.js"
python3 - "$SERVER/bin/keep" "$SERVER/extensions/copilot/native.node" <<'PY'
import pathlib,struct,sys
for name in sys.argv[1:]:
    h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H',h,18,183)
    pathlib.Path(name).write_bytes(h)
PY
python3 "$ROOT/ci/bionic-extension-exclusions.py" "$SERVER" \
  --manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" --apply
[[ ! -e "$SERVER/extensions/copilot" ]]
python3 "$ROOT/ci/bionic-extension-exclusions.py" "$SERVER" \
  --manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" --verify

echo 'PASS: exact GitHub Copilot extension is removed and absence is verified'

# A missing or mismatched extension must never be silently accepted by --apply.
mkdir -p "$SERVER/extensions/copilot"
printf '%s\n' '{"publisher":"Other","name":"copilot-chat","version":"0.76.0"}' > "$SERVER/extensions/copilot/package.json"
if python3 "$ROOT/ci/bionic-extension-exclusions.py" "$SERVER" \
  --manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: mismatched extension identity was accepted' >&2; exit 1
fi
grep -q 'extension identity mismatch' "$TMP/out"
echo 'PASS: mismatched extension identity blocks pruning'

# Manifest path tampering is rejected before touching the payload.
python3 - "$ROOT/runtime/manifest/bionic-extension-exclusions.json" "$TMP/bad.json" <<'PY'
import json,pathlib,sys
d=json.loads(pathlib.Path(sys.argv[1]).read_text()); d['exclusions'][0]['path']='extensions/../../outside'
pathlib.Path(sys.argv[2]).write_text(json.dumps(d))
PY
if python3 "$ROOT/ci/bionic-extension-exclusions.py" "$SERVER" --manifest "$TMP/bad.json" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: traversal path was accepted' >&2; exit 1
fi
grep -q 'unexpected path' "$TMP/out"
echo 'PASS: unsafe exclusion path is rejected'

# Native artifact inventory accepts only manifest-declared files under the
# exact excluded extension prefix as intentionally absent.
POLICY_SERVER="$TMP/policy-server"
mkdir -p "$POLICY_SERVER/bin" "$POLICY_SERVER/extensions/copilot"
python3 - "$POLICY_SERVER/bin/keep" "$POLICY_SERVER/extensions/copilot/native.node" <<'PY'
import pathlib,struct,sys
for name in sys.argv[1:]:
    h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H',h,18,183)
    pathlib.Path(name).write_bytes(h)
PY
printf '%s\n' '{"publisher":"GitHub","name":"copilot-chat","version":"0.76.0"}' > "$POLICY_SERVER/extensions/copilot/package.json"
python3 "$ROOT/ci/bionic-extension-exclusions.py" "$POLICY_SERVER" \
  --manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" --apply
KEEP_SHA="$(sha256sum "$POLICY_SERVER/bin/keep" | awk '{print $1}')"
cat > "$TMP/policy.json" <<JSON
{
 "schema_version":1,
 "upstream":{"version":"1.148.0","commit":"661626d0e72f97806550790a98fb87116c9db825"},
 "release_ready":true,
 "release_gate":{"blocking_dispositions":["unresolved","conditional"],"unknown_artifacts_block":true},
 "artifacts":[
  {"path":"bin/keep","format":"elf","arch":"aarch64","abi":"bionic","disposition":"keep","consumer":"fixture","evidence":"fixture"},
  {"path":"extensions/copilot/native.node","format":"elf","arch":"aarch64","abi":"glibc","disposition":"remove","consumer":"excluded extension fixture","evidence":"fixture"}
 ]
}
JSON
python3 "$ROOT/ci/native-artifact-policy.py" "$POLICY_SERVER" --policy "$TMP/policy.json" \
  --exclusions-manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" --apply
[[ "$(sha256sum "$POLICY_SERVER/bin/keep" | awk '{print $1}')" == "$KEEP_SHA" ]]
echo 'PASS: native artifact policy accepts only the manifest-declared excluded extension paths'
