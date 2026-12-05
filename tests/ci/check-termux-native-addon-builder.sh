#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SCRIPT="$ROOT/ci/build-termux-native-addons.sh"
BOOTSTRAP="$ROOT/ci/termux-toolchain-bootstrap.sh"
WORKFLOW="$ROOT/.github/workflows/ci.yml"
bash -n "$SCRIPT"
bash -n "$BOOTSTRAP"
python3 -m py_compile "$ROOT/ci/verify-addon-hashes.py" "$ROOT/ci/apply-addon-source-patch.py"
grep -Fq 'vscode_bionic_bootstrap_termux_toolchain "$ROOT" "$PREFIX" "$LOCK"' "$SCRIPT"
grep -Fq 'apt-get install -y' "$BOOTSTRAP"
grep -Fq 'vscode_bionic_get_termux_repository "$lock_file"' "$BOOTSTRAP"
grep -Fq 'git -C "$source" reset --hard "$commit"' "$SCRIPT"
grep -Fq 'actual="sha512-$(openssl dgst -sha512 -binary "$archive" | base64 -w0)"' "$SCRIPT"
grep -Fq 'python3 "$ROOT/ci/verify-addon-hashes.py" --manifest "$MANIFEST" --server-root "$OUTPUT" --mode candidate' "$SCRIPT"
grep -Fq 'readelf -h "$artifact" | grep -q '\''Machine:.*AArch64'\''' "$SCRIPT"
grep -Fq 'rustc --print target-libdir --target aarch64-linux-android' "$BOOTSTRAP"
if grep -Eq '^(termux_published_versions|require_termux_published)\(\)' "$SCRIPT"; then
  echo 'ERROR: standalone builder must not duplicate shared Termux package resolution' >&2
  exit 1
fi
if grep -Fq 'apt-get update' "$SCRIPT" || grep -Fq 'apt-get install' "$SCRIPT"; then
  echo 'ERROR: standalone builder must delegate APT bootstrap to the shared helper' >&2
  exit 1
fi
if grep -Fq 'vscode_bionic_require_termux_container' "$SCRIPT"; then
  echo 'ERROR: standalone addon builder must not invoke the full assembly container guard' >&2
  exit 1
fi
if grep -Fq -- '--mode bootstrap' "$SCRIPT"; then
  echo 'ERROR: standalone device builder must not learn or rewrite output hashes' >&2
  exit 1
fi
grep -Fq 'Build native addons independently in the pinned Bionic container' "$WORKFLOW"
grep -Fq 'bash /workspace/ci/build-termux-native-addons.sh' "$WORKFLOW"
grep -Fq 'cmp --silent "$native_addon_report" "$first_dir/addon-output-hashes.json"' "$WORKFLOW"
grep -Fq 'cmp --silent "$native_addon_report" "$second_dir/addon-output-hashes.json"' "$WORKFLOW"
python3 - "$ROOT" <<'PY'
import json,pathlib,sys
root=pathlib.Path(sys.argv[1])
lock=json.loads((root/'ci/toolchain.lock.json').read_text())
workflow=(root/'.github/workflows/ci.yml').read_text()
container=lock['termux_container']
image=f"{container['image']}@{container['digest']}"
if image not in workflow:
    raise SystemExit('GitHub Actions workflow does not use the digest-pinned Termux image from toolchain.lock.json')
if 'runs-on: ubuntu-24.04-arm' not in workflow:
    raise SystemExit('native addon build must run on the GitHub Actions ARM64 runner')
if 'docker run --rm --platform linux/arm64' not in workflow:
    raise SystemExit('native addon build must execute inside the ARM64 Termux/Bionic container')
PY
printf '%s\n' 'PASS: standalone addon builder bootstraps the locked Termux toolchain, runs in GitHub Actions on pinned Bionic, and is hash-compared with both assembly builds'
