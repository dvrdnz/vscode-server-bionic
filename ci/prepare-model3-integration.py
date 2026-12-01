#!/usr/bin/env python3
"""Historical one-shot migration; the consolidated Model 3 candidate must not need it."""
from __future__ import annotations
import json
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ASSEMBLY = ROOT / "ci" / "assemble-termux-runtime.sh"
POLICY = ROOT / "runtime" / "manifest" / "native-artifacts.json"
POLICY_BLOCK = r'''log 'Enforce the upstream native ELF artifact policy'
python3 "$ROOT/ci/native-artifact-policy.py" \
  "$PAYLOAD/server" \
  --policy "$ROOT/runtime/manifest/native-artifacts.json" \
  --apply
'''
PATCH_COPY = 'cp -a "$PATCH_STAGING/." "$PAYLOAD/server/"\n'
REMOVE_PATHS = {
    "node_modules/@microsoft/copilot-sdk-linux-arm64/prebuilds/linux-arm64/copilot-runtime",
    "node_modules/@microsoft/copilot-sdk-linux-arm64/prebuilds/linux-arm64/runtime.node",
}

def backup(path: Path) -> Path:
    target = path.with_name(path.name + ".pre-model3.bak")
    if target.exists():
        raise SystemExit(f"ERROR: refusing to overwrite backup: {target}")
    shutil.copy2(path, target)
    return target

def main() -> None:
    assembly = ASSEMBLY.read_text()
    current_policy = json.loads(POLICY.read_text())
    current_entries = {item.get("path"): item for item in current_policy.get("artifacts", []) if isinstance(item, dict)}
    vsce_path = "node_modules/@vscode/vsce-sign/bin/vsce-sign"
    blockers = any(item.get("disposition") in {"unresolved", "conditional"} for item in current_policy.get("artifacts", []))
    model3_removals_present = all(current_entries.get(path, {}).get("disposition") == "remove" for path in REMOVE_PATHS)
    if ("bionic-extension-signatures.py" in assembly
            and current_entries.get(vsce_path, {}).get("disposition") == "remove"
            and model3_removals_present
            and current_policy.get("release_ready") is False
            and not blockers):
        print("ALREADY-PREPARED: final Model 3 policy and signature exclusion are present; no files changed")
        return
    if assembly.count(POLICY_BLOCK) != 1:
        raise SystemExit("ERROR: expected exactly one original native-artifact apply block; assembly unchanged")
    if assembly.count(PATCH_COPY) != 1:
        raise SystemExit("ERROR: expected exactly one patch staging copy; assembly unchanged")
    moved = assembly.replace(POLICY_BLOCK, "", 1)
    moved = moved.replace(PATCH_COPY, PATCH_COPY + POLICY_BLOCK, 1)

    data = json.loads(POLICY.read_text())
    entries = data.get("artifacts")
    if not isinstance(entries, list):
        raise SystemExit("ERROR: native artifact policy has no artifacts array")
    by_path = {item.get("path"): item for item in entries if isinstance(item, dict)}
    if not REMOVE_PATHS.issubset(by_path):
        raise SystemExit("ERROR: one or more Microsoft SDK runtime paths are absent from policy")
    invalid = {path: by_path[path].get("disposition") for path in REMOVE_PATHS
               if by_path[path].get("disposition") != "unresolved"}
    if invalid:
        raise SystemExit(f"ERROR: expected both Microsoft SDK runtime entries unresolved; got {invalid}")
    if data.get("release_ready") is not False:
        raise SystemExit("ERROR: expected release_ready=false before Model 3 preparation")

    assembly_backup = backup(ASSEMBLY)
    policy_backup = backup(POLICY)
    for path in REMOVE_PATHS:
        by_path[path]["disposition"] = "remove"
    ASSEMBLY.write_text(moved)
    POLICY.write_text(json.dumps(data, indent=2) + "\n")
    print("PASS: native-artifact apply now runs after exact-byte server patches")
    print("PASS: Microsoft SDK runtime binaries marked remove after consumer disablement")
    print(f"Backup: {assembly_backup}")
    print(f"Backup: {policy_backup}")

if __name__ == "__main__":
    main()
