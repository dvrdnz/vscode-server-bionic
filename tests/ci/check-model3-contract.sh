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
if a["base_provenance"] != "verified_prior_patch:server-main-node-options":
    raise SystemExit("FAIL: Agent Host patch provenance must name the preceding Node-options patch")
if b["base_provenance"] != "verified_prior_patch:bionic-disable-agent-host":
    raise SystemExit("FAIL: Copilot command patch provenance must name the preceding Agent Host patch")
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
packaging_path=ROOT / "packaging/build-deb.sh"
packaging=packaging_path.read_text()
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
# The Model 3 preparation stage must never be able to open the release gate
# on its own. The gate may only be open when the manifest is complete: every
# addon output hash pinned and every required evidence gate closed. The
# deliberate release flip is a separate commit that satisfies this rule.
evidence=policy.get("release_gate",{}).get("required_evidence",{})
addons=json.loads((ROOT/"runtime/manifest/addons.json").read_text()).get("addons",[])
pending=[item.get("name") for item in addons if item.get("sha256") is None]
if policy.get("release_ready") is True and (pending or not all(evidence.values())):
    raise SystemExit("FAIL: the release gate must not be open while the manifest is incomplete")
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
if pending and policy.get("release_ready") is not False:
    raise SystemExit("FAIL: pending native addon output hashes must keep the release gate closed")
signature_script=(ROOT / "ci/bionic-extension-signatures.py").read_text()
if ("--apply" not in signature_script
        or "out/server-main.js" not in signature_script
        or "async\\s+downloadExtension" not in signature_script
        or "this\\.extensionsDownloader\\.download" not in signature_script
        or "=false;/* {MARKER} */" not in signature_script
        or "default: false" in signature_script):
    raise SystemExit("FAIL: Bionic signature policy must force the server downloader flag false in the bundled server-main consumer")
if "bionic-extension-signatures.py" in assembly and "python3 \"$ROOT/ci/bionic-extension-signatures.py\"" in assembly:
    raise SystemExit("FAIL: signature transform must not run before exact patch-result hashes are checked")
patch_chain_check = packaging.find("tools/apply_patches.py")
patch_final_flag = packaging.find("--verify-final", patch_chain_check)
signature_apply = packaging.find('bionic-extension-signatures.py" "$PAYLOAD/server" --apply')
signature_remove = packaging.find('bionic-extension-signatures.py" "$PAYLOAD/server" --remove-package')
signature_verify = packaging.find('bionic-extension-signatures.py" "$PAYLOAD/server" --verify')
if not (0 <= patch_chain_check < patch_final_flag < signature_apply < signature_remove < signature_verify):
    raise SystemExit("FAIL: packaging must verify each patch chain's final hash before applying/removing/verifying the signature policy")
print("PASS: Microsoft/GitHub Copilot runtimes and shim are removed; kerberos is replaced; signature verification is disabled; vsce-sign is removed; no unresolved ELF blockers remain")
PY
python3 -m unittest discover -s "$ROOT/tests" -p 'test_apply_patches.py' -v
