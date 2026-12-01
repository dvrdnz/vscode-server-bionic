#!/usr/bin/env python3
"""Historical one-shot migration; the consolidated Model 3 contract is already versioned."""
from pathlib import Path

path = Path(__file__).resolve().parents[1] / "tests/ci/check-pipeline-contract.sh"
text = path.read_text()
if "signature_disable_line=" in text and "--apply --bootstrap" in text:
    print("ALREADY-UPDATED: final Model 3 signature and bootstrap ordering contract is present")
    raise SystemExit(0)
old = '''policy_line="$(grep -nF 'ci/native-artifact-policy.py' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
extract_line="$(grep -nF 'python3 "$ROOT/ci/extract-server.py"' "$ASSEMBLY" | cut -d: -f1)"
patch_line="$(grep -nF "log 'Apply exact-byte VS Code patches'" "$ASSEMBLY" | cut -d: -f1)"
[[ -n "$policy_line" && -n "$extract_line" && -n "$patch_line" && "$extract_line" -lt "$policy_line" && "$policy_line" -lt "$patch_line" ]] || {
  echo 'ERROR: native artifact policy must run after upstream extraction and before patch/build steps' >&2; exit 1;
}
grep -Fq -- '--apply' "$ASSEMBLY" || { echo 'ERROR: native artifact policy is not applied in assembly' >&2; exit 1; }
'''
new = '''extract_line="$(grep -nF 'python3 "$ROOT/ci/extract-server.py"' "$ASSEMBLY" | cut -d: -f1)"
patch_line="$(grep -nF "log 'Apply exact-byte VS Code patches'" "$ASSEMBLY" | cut -d: -f1)"
patch_copy_line="$(grep -nF 'cp -a "$PATCH_STAGING/." "$PAYLOAD/server/"' "$ASSEMBLY" | cut -d: -f1)"
policy_apply_line="$(grep -nF 'python3 "$ROOT/ci/native-artifact-policy.py"' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
addons_line="$(grep -nF "log 'Build the upstream native addons'" "$ASSEMBLY" | cut -d: -f1)"
[[ -n "$extract_line" && -n "$patch_line" && -n "$patch_copy_line" && -n "$policy_apply_line" && -n "$addons_line" && "$extract_line" -lt "$patch_line" && "$patch_line" -lt "$patch_copy_line" && "$patch_copy_line" -lt "$policy_apply_line" && "$policy_apply_line" -lt "$addons_line" ]] || {
  echo 'ERROR: required order is upstream extraction, exact-byte consumer patches, native artifact policy, then addon/build steps' >&2; exit 1;
}
grep -Fq -- '--apply' "$ASSEMBLY" || { echo 'ERROR: native artifact policy is not applied in assembly' >&2; exit 1; }
'''
if old not in text:
    if new in text:
        print("ALREADY-UPDATED: Model 3 pipeline ordering assertion is present")
        raise SystemExit(0)
    raise SystemExit("ERROR: expected stale pipeline assertion not found; no file changed")
path.write_text(text.replace(old, new, 1))
print("PASS: pipeline contract now requires extract -> exact-byte patches -> native policy -> addon build")
