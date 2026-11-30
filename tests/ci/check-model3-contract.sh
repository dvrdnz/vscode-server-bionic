#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
python3 - "$ROOT/runtime/manifest/patches.json" <<'PY'
import json, sys
from pathlib import Path
m=json.loads(Path(sys.argv[1]).read_text())
entries=m.get("patches", [])
ids=[p.get("id") for p in entries]
required=["bionic-disable-agent-host", "bionic-disable-copilot-sandbox-certificate-commands"]
for ident in required:
    if ids.count(ident) != 1:
        raise SystemExit(f"FAIL: expected exactly one patch descriptor {ident}")
by_id={p["id"]:p for p in entries}
a=by_id["bionic-disable-agent-host"]
b=by_id["bionic-disable-copilot-sandbox-certificate-commands"]
if a["target_file"] != "out/server-main.js" or b["target_file"] != "out/server-main.js":
    raise SystemExit("FAIL: Model 3 patches must target server-main.js")
if b["base_sha256"] != a["result_sha256"]:
    raise SystemExit("FAIL: ordered server-main patch hash chain is broken")
if entries.index(a) >= entries.index(b):
    raise SystemExit("FAIL: Model 3 patch order is incorrect")
print("PASS: Model 3 patch IDs and ordered server-main SHA-256 chain")
PY
python3 - "$ROOT/ci/assemble-termux-runtime.sh" "$ROOT/runtime/manifest/native-artifacts.json" <<'PY'
import json, sys
from pathlib import Path
assembly_path=Path(sys.argv[1])
ROOT=assembly_path.resolve().parents[1]
assembly=assembly_path.read_text()
copy='cp -a "$PATCH_STAGING/." "$PAYLOAD/server/"'
exclude="log 'Exclude GitHub Copilot from the Bionic Model 3 server profile'"
apply="log 'Enforce the upstream native ELF artifact policy'"
if assembly.count(copy) != 1 or assembly.count(exclude) != 1 or assembly.count(apply) != 1 or not (assembly.index(copy) < assembly.index(exclude) < assembly.index(apply)):
    raise SystemExit("FAIL: required order is patched server copy, reviewed GitHub Copilot exclusion, then native-artifact policy")
policy=json.loads(Path(sys.argv[2]).read_text())
entries={item["path"]:item for item in policy["artifacts"]}
removed={
 "node_modules/@microsoft/copilot-sdk-linux-arm64/prebuilds/linux-arm64/copilot-runtime",
 "node_modules/@microsoft/copilot-sdk-linux-arm64/prebuilds/linux-arm64/runtime.node",
}
if any(entries.get(path,{}).get("disposition") != "remove" for path in removed):
    raise SystemExit("FAIL: Microsoft SDK runtime artifacts are not both marked remove")
if policy.get("release_ready") is not False:
    raise SystemExit("FAIL: Model 3 preparation must not open the release gate")
copilot_paths={
 "extensions/copilot/node_modules/@github/copilot/sdk/prebuilds/linux-arm64/runtime.node",
 "extensions/copilot/node_modules/@github/copilot/sdk/prebuilds/linux-arm64/cli-native.node",
 "extensions/copilot/node_modules/@github/copilot/sdk/ripgrep/bin/linux-arm64/rg",
 "extensions/copilot/node_modules/@github/copilot/sdk/tgrep/bin/linux-arm64/tgrep",
 "extensions/copilot/node_modules/@github/copilot/tgrep/bin/linux-arm64/tgrep",
}
if any(entries.get(path,{}).get("disposition") != "remove" for path in copilot_paths):
    raise SystemExit("FAIL: all five GitHub Copilot extension ELF artifacts must be marked remove")
if entries.get("bin/copilot-shim/copilot",{}).get("disposition") != "remove":
    raise SystemExit("FAIL: Copilot CLI shim must be removed with its sole GitHub Copilot extension consumer")
kerberos="node_modules/kerberos/build/Release/kerberos.node"
vsce="node_modules/@vscode/vsce-sign/bin/vsce-sign"
if entries.get(kerberos,{}).get("disposition") != "replace":
    raise SystemExit("FAIL: kerberos must be replaced by the pinned Bionic build")
if entries.get(vsce,{}).get("disposition") != "remove":
    raise SystemExit("FAIL: vsce-sign must be removed after signature verification is disabled")
if any(item.get("disposition") == "unresolved" for item in policy["artifacts"]):
    raise SystemExit("FAIL: unresolved native ELF blockers remain")
if policy.get("release_ready") is not False:
    raise SystemExit("FAIL: pending native addon output hashes must keep the release gate closed")
signature_script=(ROOT / "ci/bionic-extension-signatures.py").read_text()
if "--apply" not in signature_script or "return void 0" not in signature_script or "default: false" not in signature_script:
    raise SystemExit("FAIL: Bionic signature verification bypass is incomplete")
if 'bionic-extension-signatures.py" "$PAYLOAD/server" --apply' not in assembly:
    raise SystemExit("FAIL: assembly does not disable extension signature verification")
if 'bionic-extension-signatures.py" "$PAYLOAD/server" --remove-package' not in assembly:
    raise SystemExit("FAIL: assembly does not remove the vsce-sign package")
print("PASS: Microsoft/GitHub Copilot runtimes and shim are removed; kerberos is replaced; signature verification is disabled; vsce-sign is removed; no unresolved ELF blockers remain")
PY
python3 -m unittest discover -s "$ROOT/tests" -p 'test_apply_patches.py' -v
