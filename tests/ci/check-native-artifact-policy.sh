#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SERVER="$TMP/server"
mkdir -p "$SERVER/bin"
python3 - "$SERVER/bin/keep" "$SERVER/bin/remove" "$SERVER/bin/replace" <<'PY'
import pathlib, struct, sys
for name in sys.argv[1:]:
    header = bytearray(64)
    header[:4] = b'\x7fELF'
    header[4] = 2
    header[5] = 1
    struct.pack_into('<H', header, 18, 183)
    pathlib.Path(name).write_bytes(header)
PY
UPSTREAM_REPLACE_SHA="$(sha256sum "$SERVER/bin/replace" | awk '{print $1}')"
cat > "$TMP/policy.json" <<JSON
{
  "schema_version": 1,
  "upstream": {"version": "1.148.0", "commit": "661626d0e72f97806550790a98fb87116c9db825"},
  "release_ready": true,
  "release_gate": {"blocking_dispositions": ["unresolved", "conditional"], "unknown_artifacts_block": true},
  "artifacts": [
    {"path": "bin/keep", "format": "elf", "arch": "aarch64", "abi": "bionic", "disposition": "keep", "consumer": "test", "evidence": "fixture"},
    {"path": "bin/remove", "format": "elf", "arch": "aarch64", "abi": "linux", "disposition": "remove", "consumer": "test", "evidence": "fixture"},
    {"path": "bin/replace", "format": "elf", "arch": "aarch64", "abi": "bionic", "disposition": "replace", "replacement": {"path": "bin/replace", "upstream_sha256": "$UPSTREAM_REPLACE_SHA"}, "consumer": "test", "evidence": "fixture"}
  ]
}
JSON
python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --apply >/dev/null
[[ -f "$SERVER/bin/keep" && -f "$SERVER/bin/replace" && ! -e "$SERVER/bin/remove" ]]
if python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --verify-replacements >"$TMP/out" 2>&1; then
  echo 'FAIL: unchanged upstream binary was accepted as replacement' >&2; exit 1
fi
grep -q 'byte-identical to upstream artifact' "$TMP/out"
echo 'PASS: unchanged upstream binary is rejected as replacement'
printf 'BIONIC-REBUILT-FIXTURE' >> "$SERVER/bin/replace"
python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --verify-replacements >/dev/null
echo 'PASS: changed target-architecture replacement is accepted'
echo 'PASS: keep/remove dispositions are applied safely'
python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --verify-final >/dev/null
echo 'PASS: final ELF inventory contains only declared keep/replace artifacts'
python3 - "$SERVER/bin/unclassified" <<'PYUNK'
import pathlib,struct,sys
p=pathlib.Path(sys.argv[1]); h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H',h,18,183); p.write_bytes(h)
PYUNK
if python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --verify-final >"$TMP/out" 2>&1; then
  echo 'FAIL: final verification accepted an unclassified ELF' >&2; exit 1
fi
grep -q 'unclassified ELF artifacts remain' "$TMP/out"
echo 'PASS: final ELF inventory rejects unclassified binaries'
rm -f "$SERVER/bin/unclassified"
ln -s /etc/passwd "$SERVER/bin/escaping-link"
if python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --verify-final >"$TMP/out" 2>&1; then
  echo 'FAIL: final verification accepted a symlink escaping the payload root' >&2; exit 1
fi
grep -q 'symlink is broken or escapes payload root' "$TMP/out"
echo 'PASS: final ELF inventory rejects symlinks escaping the payload root'
rm -f "$SERVER/bin/escaping-link"

# The server/node symlink is the one reviewed exception: it must resolve to the bundled runtime Node.
NODE_PAYLOAD="$TMP/node-payload"
mkdir -p "$NODE_PAYLOAD/server" "$NODE_PAYLOAD/runtime/bin"
python3 - "$NODE_PAYLOAD/runtime/bin/node" <<'PYNODE'
import pathlib,struct,sys
h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H',h,18,183); pathlib.Path(sys.argv[1]).write_bytes(h+b'BIONIC-NODE')
PYNODE
ln -s ../runtime/bin/node "$NODE_PAYLOAD/server/node"
NODE_UPSTREAM_SHA="$(printf 'upstream-node' | sha256sum | awk '{print $1}')"
cat > "$TMP/node-policy.json" <<JSONNODE
{"schema_version":1,"upstream":{"version":"1.148.0","commit":"661626d0e72f97806550790a98fb87116c9db825"},"release_ready":true,"release_gate":{"blocking_dispositions":["unresolved","conditional"],"unknown_artifacts_block":true},"artifacts":[{"path":"node","format":"elf","arch":"aarch64","abi":"linux","disposition":"replace","replacement":{"path":"runtime/bin/node","upstream_sha256":"$NODE_UPSTREAM_SHA"},"consumer":"test","evidence":"fixture"}]}
JSONNODE
python3 "$ROOT/ci/native-artifact-policy.py" "$NODE_PAYLOAD/server" --policy "$TMP/node-policy.json" --replacement-root "$NODE_PAYLOAD" --verify-final >/dev/null
echo 'PASS: final inventory verifies the reviewed bundled Node symlink and replacement'

# Shared add-on replacements are built once, then copied byte-identically into
# every commit-specific server tree. The policy root remains PAYLOAD.
ADDON_PAYLOAD="$TMP/addon-payload"
ADDON_PATH="node_modules/example-addon/build/Release/example.node"
mkdir -p "$ADDON_PAYLOAD/shared-addons/$(dirname "$ADDON_PATH")" "$ADDON_PAYLOAD/server/$(dirname "$ADDON_PATH")"
python3 - "$ADDON_PAYLOAD/shared-addons/$ADDON_PATH" <<'PYADDON'
import pathlib,struct,sys
h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H',h,18,183)
pathlib.Path(sys.argv[1]).write_bytes(h+b'BIONIC-ADDON')
PYADDON
cp "$ADDON_PAYLOAD/shared-addons/$ADDON_PATH" "$ADDON_PAYLOAD/server/$ADDON_PATH"
cat > "$TMP/addon-policy.json" <<'JSONADDON'
{"schema_version":1,"upstream":{"version":"1.148.0","commit":"661626d0e72f97806550790a98fb87116c9db825"},"release_ready":false,"release_gate":{"blocking_dispositions":["unresolved","conditional"],"unknown_artifacts_block":true},"artifacts":[{"path":"node_modules/example-addon/build/Release/example.node","format":"elf","arch":"aarch64","abi":"bionic","disposition":"replace","replacement":{"path":"shared-addons/node_modules/example-addon/build/Release/example.node","upstream_sha256":"0000000000000000000000000000000000000000000000000000000000000000"},"consumer":"test","evidence":"fixture"}]}
JSONADDON
python3 "$ROOT/ci/native-artifact-policy.py" "$ADDON_PAYLOAD/server" --policy "$TMP/addon-policy.json" --replacement-root "$ADDON_PAYLOAD" --verify-replacements --bootstrap >/dev/null
python3 "$ROOT/ci/native-artifact-policy.py" "$ADDON_PAYLOAD/server" --policy "$TMP/addon-policy.json" --replacement-root "$ADDON_PAYLOAD" --verify-final >/dev/null
echo 'PASS: shared addon replacement verifies against byte-identical server copy'
printf 'MUTATED' >> "$ADDON_PAYLOAD/server/$ADDON_PATH"
if python3 "$ROOT/ci/native-artifact-policy.py" "$ADDON_PAYLOAD/server" --policy "$TMP/addon-policy.json" --replacement-root "$ADDON_PAYLOAD" --verify-final >"$TMP/out" 2>&1; then
  echo 'FAIL: final verification accepted a server addon differing from the shared replacement' >&2; exit 1
fi
grep -q 'differs from its declared replacement source' "$TMP/out"
echo 'PASS: final verification rejects a server addon that differs from shared replacement bytes'

# A bootstrap payload may be built while output hashes remain pending, but its release gate stays closed.
BOOTSTRAP_SERVER="$TMP/bootstrap-server"
mkdir -p "$BOOTSTRAP_SERVER/bin"
python3 - "$BOOTSTRAP_SERVER/bin/keep" "$BOOTSTRAP_SERVER/bin/remove" "$BOOTSTRAP_SERVER/bin/replace" <<'PYBOOT'
import pathlib, struct, sys
for name in sys.argv[1:]:
    h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H', h, 18, 183)
    pathlib.Path(name).write_bytes(h)
PYBOOT
python3 - "$TMP/policy.json" "$TMP/bootstrap-policy.json" <<'PYBOOT'
import json, pathlib, sys
source=pathlib.Path(sys.argv[1]); target=pathlib.Path(sys.argv[2])
d=json.loads(source.read_text()); d['release_ready']=False
for item in d['artifacts']:
    if item['disposition']=='conditional': item['disposition']='keep'
target.write_text(json.dumps(d))
PYBOOT
python3 "$ROOT/ci/native-artifact-policy.py" "$BOOTSTRAP_SERVER" --policy "$TMP/bootstrap-policy.json" --apply --bootstrap >"$TMP/out"
grep -q 'bootstrap; release gate remains closed' "$TMP/out"
[[ ! -e "$BOOTSTRAP_SERVER/bin/remove" ]]
echo 'PASS: resolved bootstrap policy applies with release_ready=false'
printf 'BIONIC-REBUILT-FIXTURE' >> "$BOOTSTRAP_SERVER/bin/replace"
python3 "$ROOT/ci/native-artifact-policy.py" "$BOOTSTRAP_SERVER" --policy "$TMP/bootstrap-policy.json" --verify-replacements --bootstrap >/dev/null
echo 'PASS: bootstrap verifies replacement artifacts while release gate remains closed'
python3 - "$BOOTSTRAP_SERVER/bin/remove" <<'PYRESTORE'
import pathlib, struct, sys
h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H', h, 18, 183)
pathlib.Path(sys.argv[1]).write_bytes(h)
PYRESTORE
if python3 "$ROOT/ci/native-artifact-policy.py" "$BOOTSTRAP_SERVER" --policy "$TMP/bootstrap-policy.json" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: non-bootstrap apply accepted release_ready=false' >&2; exit 1
fi
grep -q 'manifest release_ready is not true' "$TMP/out"
echo 'PASS: non-bootstrap apply rejects release_ready=false'
if python3 "$ROOT/ci/native-artifact-policy.py" "$BOOTSTRAP_SERVER" --policy "$TMP/bootstrap-policy.json" --verify-replacements >"$TMP/out" 2>&1; then
  echo 'FAIL: release verification accepted release_ready=false' >&2; exit 1
fi
grep -q 'manifest release_ready is not true' "$TMP/out"
echo 'PASS: release verification remains blocked while output hashes are pending'

# Restore the remove fixture for the remaining negative tests.
python3 - "$SERVER/bin/remove" <<'PYFIX'
import pathlib, struct, sys
h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H', h, 18, 183)
pathlib.Path(sys.argv[1]).write_bytes(h)
PYFIX

# Unknown ELF files must block before any mutation.
cp "$SERVER/bin/keep" "$SERVER/bin/unknown"
if python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: unknown ELF did not block policy' >&2; exit 1
fi
grep -q 'unclassified upstream ELF artifacts' "$TMP/out"
echo 'PASS: unknown ELF artifacts block policy'
rm "$SERVER/bin/unknown"
# Restore the removed fixture so subsequent tests exercise their intended condition.
python3 - "$SERVER/bin/remove" <<'PYFIX'
import pathlib, struct, sys
h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H', h, 18, 183)
pathlib.Path(sys.argv[1]).write_bytes(h)
PYFIX

# Conditional and unresolved entries must block release.
python3 - "$TMP/policy.json" <<'PY'
import json, pathlib, sys
p=pathlib.Path(sys.argv[1]); d=json.loads(p.read_text())
d['artifacts'][0]['disposition']='conditional'
p.write_text(json.dumps(d))
PY
if python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: conditional artifact did not block release' >&2; exit 1
fi
grep -q 'release blocked' "$TMP/out"
echo 'PASS: conditional artifacts block release'
if python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" --apply --bootstrap >"$TMP/out" 2>&1; then
  echo 'FAIL: bootstrap accepted a conditional artifact' >&2; exit 1
fi
grep -q 'release blocked' "$TMP/out"
echo 'PASS: bootstrap also blocks conditional artifacts'


# Legacy free-text replacement metadata must be rejected.
python3 - "$TMP/policy.json" <<'PYBAD'
import json, pathlib, sys
p=pathlib.Path(sys.argv[1]); d=json.loads(p.read_text())
d['artifacts'][2]['replacement']='Bionic fixture (legacy free text)'
p.write_text(json.dumps(d))
PYBAD
if python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" >"$TMP/out" 2>&1; then
  echo 'FAIL: legacy free-text replacement metadata was accepted' >&2; exit 1
fi
grep -q 'structured replacement object' "$TMP/out"
echo 'PASS: unstructured replacement metadata is rejected'

# Missing policy paths and architecture mismatches are rejected.
python3 - "$TMP/policy.json" "$UPSTREAM_REPLACE_SHA" <<'PY'
import json, pathlib, sys
p=pathlib.Path(sys.argv[1]); d=json.loads(p.read_text())
d['artifacts'][0]['path']='bin/missing'
d['artifacts'][0]['disposition']='keep'
d['artifacts'][2]['replacement']={'path':'bin/replace','upstream_sha256':sys.argv[2]}
p.write_text(json.dumps(d))
PY
if python3 "$ROOT/ci/native-artifact-policy.py" "$SERVER" --policy "$TMP/policy.json" >"$TMP/out" 2>&1; then
  echo 'FAIL: missing policy path did not block' >&2; exit 1
fi
grep -q 'policy paths missing' "$TMP/out"
echo 'PASS: missing policy paths block policy'

# Static ABI classification: a keep artifact declared as a static binary must
# really have no interpreter and no dynamic dependency, and its upstream bytes
# must match the pinned digest.
STATIC_DIR="$TMP/static-fixtures"
mkdir -p "$STATIC_DIR/static/bin" "$STATIC_DIR/dynamic/bin"
python3 - "$STATIC_DIR/static/bin/static-kept" "$STATIC_DIR/dynamic/bin/static-kept" "$STATIC_DIR/dynamic/bin/dynamic-claimed" <<'PY'
import pathlib, struct, sys

def header():
    h = bytearray(64)
    h[:4] = b'\x7fELF'
    h[4] = 2
    h[5] = 1
    struct.pack_into('<H', h, 18, 183)
    return h

static_one, static_two, dynamic = (pathlib.Path(p) for p in sys.argv[1:4])
static_one.write_bytes(header())
static_two.write_bytes(header())

# Same ELF, but with one PT_INTERP program header: it is no longer static.
claimed = bytearray(header())
struct.pack_into('<Q', claimed, 32, 64)      # e_phoff
struct.pack_into('<H', claimed, 54, 56)      # e_phentsize
struct.pack_into('<H', claimed, 56, 1)       # e_phnum
claimed += bytearray(56)
struct.pack_into('<I', claimed, 64, 3)       # p_type = PT_INTERP
dynamic.write_bytes(claimed)
PY
STATIC_SHA="$(sha256sum "$STATIC_DIR/static/bin/static-kept" | awk '{print $1}')"
DYNAMIC_SHA="$(sha256sum "$STATIC_DIR/dynamic/bin/dynamic-claimed" | awk '{print $1}')"
cat > "$TMP/static-policy.json" <<JSON
{
  "schema_version": 1,
  "upstream": {"version": "1.148.0", "commit": "661626d0e72f97806550790a98fb87116c9db825"},
  "release_ready": true,
  "release_gate": {"blocking_dispositions": ["unresolved", "conditional"], "unknown_artifacts_block": true},
  "artifacts": [
    {"path": "bin/static-kept", "format": "elf", "arch": "aarch64", "abi": "static-musl", "disposition": "keep", "upstream_sha256": "$STATIC_SHA", "consumer": "test", "evidence": "fixture"}
  ]
}
JSON
python3 "$ROOT/ci/native-artifact-policy.py" "$STATIC_DIR/static" --policy "$TMP/static-policy.json" --apply >/dev/null
python3 "$ROOT/ci/native-artifact-policy.py" "$STATIC_DIR/static" --policy "$TMP/static-policy.json" --verify-final >/dev/null
echo 'PASS: a genuinely static artifact is accepted and its digest is verified'

cat > "$TMP/static-dynamic-policy.json" <<JSON
{
  "schema_version": 1,
  "upstream": {"version": "1.148.0", "commit": "661626d0e72f97806550790a98fb87116c9db825"},
  "release_ready": true,
  "release_gate": {"blocking_dispositions": ["unresolved", "conditional"], "unknown_artifacts_block": true},
  "artifacts": [
    {"path": "bin/static-kept", "format": "elf", "arch": "aarch64", "abi": "static-musl", "disposition": "keep", "upstream_sha256": "$STATIC_SHA", "consumer": "test", "evidence": "fixture"},
    {"path": "bin/dynamic-claimed", "format": "elf", "arch": "aarch64", "abi": "static-musl", "disposition": "keep", "upstream_sha256": "$DYNAMIC_SHA", "consumer": "test", "evidence": "fixture"}
  ]
}
JSON
if python3 "$ROOT/ci/native-artifact-policy.py" "$STATIC_DIR/dynamic" --policy "$TMP/static-dynamic-policy.json" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: an artifact with an interpreter was accepted as static' >&2; exit 1
fi
grep -q 'classified as static is not static' "$TMP/out"
echo 'PASS: an artifact with a dynamic interpreter is rejected as static'

cat > "$TMP/static-wrong-digest-policy.json" <<JSON
{
  "schema_version": 1,
  "upstream": {"version": "1.148.0", "commit": "661626d0e72f97806550790a98fb87116c9db825"},
  "release_ready": true,
  "release_gate": {"blocking_dispositions": ["unresolved", "conditional"], "unknown_artifacts_block": true},
  "artifacts": [
    {"path": "bin/static-kept", "format": "elf", "arch": "aarch64", "abi": "static-musl", "disposition": "keep", "upstream_sha256": "0000000000000000000000000000000000000000000000000000000000000000", "consumer": "test", "evidence": "fixture"}
  ]
}
JSON
if python3 "$ROOT/ci/native-artifact-policy.py" "$STATIC_DIR/static" --policy "$TMP/static-wrong-digest-policy.json" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: a static artifact with a mismatched upstream digest was accepted' >&2; exit 1
fi
grep -q 'upstream artifact digest mismatch' "$TMP/out"
echo 'PASS: a static artifact with a mismatched upstream digest is rejected'

cat > "$TMP/static-missing-digest-policy.json" <<JSON
{
  "schema_version": 1,
  "upstream": {"version": "1.148.0", "commit": "661626d0e72f97806550790a98fb87116c9db825"},
  "release_ready": true,
  "release_gate": {"blocking_dispositions": ["unresolved", "conditional"], "unknown_artifacts_block": true},
  "artifacts": [
    {"path": "bin/static-kept", "format": "elf", "arch": "aarch64", "abi": "static-musl", "disposition": "keep", "consumer": "test", "evidence": "fixture"}
  ]
}
JSON
if python3 "$ROOT/ci/native-artifact-policy.py" "$STATIC_DIR/static" --policy "$TMP/static-missing-digest-policy.json" --apply >"$TMP/out" 2>&1; then
  echo 'FAIL: a static artifact without a pinned upstream digest was accepted' >&2; exit 1
fi
grep -q 'requires a lowercase SHA-256 upstream_sha256' "$TMP/out"
echo 'PASS: a static artifact without a pinned upstream digest is rejected'
