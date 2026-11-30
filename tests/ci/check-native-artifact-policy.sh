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
