#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ASSEMBLY="$ROOT/ci/assemble-termux-runtime.sh"
PACKAGING="$ROOT/packaging/build-deb.sh"
WORKFLOW="$ROOT/.github/workflows/ci.yml"

count="$(grep -cF 'bash "$ROOT/packaging/build-deb.sh"' "$ASSEMBLY")"
[[ "$count" -eq 1 ]] || { echo "ERROR: expected one packaging invocation, found $count" >&2; exit 1; }
grep -Fq 'git -C "$source" submodule update --init --recursive' "$ASSEMBLY" || {
  echo 'ERROR: pinned upstream submodules are not initialized' >&2; exit 1;
}
grep -Fq 'rust-std-aarch64-linux-android=$RUST_STD_ANDROID_VERSION' "$ASSEMBLY" || {
  echo 'ERROR: Android Rust standard library is not installed at its locked version' >&2; exit 1;
}
grep -Fq 'rust_std_aarch64_linux_android' "$ROOT/ci/toolchain.lock.json" || {
  echo 'ERROR: Android Rust standard library version is not pinned' >&2; exit 1;
}
grep -Fq 'dpkg-query -W -f='"'"'${Version}'"'"' rust-std-aarch64-linux-android' "$ASSEMBLY" || {
  echo 'ERROR: Android Rust standard library package version is not checked' >&2; exit 1;
}
grep -Fq 'vscode_bionic_require_termux_container "$TERMUX_IMAGE_REF"' "$ASSEMBLY" || {
  echo 'ERROR: assembly does not enforce the pinned container guard' >&2; exit 1;
}
guard_line="$(grep -nF 'vscode_bionic_require_termux_container "$TERMUX_IMAGE_REF"' "$ASSEMBLY" | cut -d: -f1)"
pkg_update_line="$(grep -nF 'pkg update -y' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
[[ -n "$guard_line" && -n "$pkg_update_line" && "$guard_line" -lt "$pkg_update_line" ]] || {
  echo 'ERROR: container guard must run before pkg update' >&2; exit 1;
}
pkg_install_line="$(grep -nF 'pkg install -y nodejs-lts' "$ASSEMBLY" | cut -d: -f1)"
python_need_line="$(grep -nF 'need python3' "$ASSEMBLY" | cut -d: -f1)"
first_python_lock_read_line="$(grep -nF '="$(get_toolchain ' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
lock_parser_line="$(grep -nF 'source "$ROOT/ci/toolchain-lock.sh"' "$ASSEMBLY" | cut -d: -f1)"
rust_std_lock_line="$(grep -nF 'RUST_STD_ANDROID_VERSION="$(vscode_bionic_get_rust_std_version "$TOOLCHAIN_LOCK")"' "$ASSEMBLY" | cut -d: -f1)"
image_lock_line="$(grep -nF 'TERMUX_IMAGE_REF="$(vscode_bionic_get_termux_image_ref "$TOOLCHAIN_LOCK")"' "$ASSEMBLY" | cut -d: -f1)"
[[ -n "$pkg_install_line" && -n "$python_need_line" && "$pkg_install_line" -lt "$python_need_line" ]] || {
  echo 'ERROR: python3 must be installed before it is required' >&2; exit 1;
}
[[ -n "$first_python_lock_read_line" && "$pkg_install_line" -lt "$first_python_lock_read_line" ]] || {
  echo 'ERROR: Python-backed lock reads must start only after Python installation' >&2; exit 1;
}
[[ -n "$lock_parser_line" && "$lock_parser_line" -lt "$guard_line" ]] || {
  echo 'ERROR: shell-only lock parser must be loaded before container identity validation' >&2; exit 1;
}
[[ -n "$rust_std_lock_line" && "$rust_std_lock_line" -lt "$guard_line" ]] || {
  echo 'ERROR: early Rust std pin must be read without Python before container validation' >&2; exit 1;
}
[[ -n "$image_lock_line" && "$image_lock_line" -lt "$guard_line" ]] || {
  echo 'ERROR: exact image/digest must be read without Python before container validation' >&2; exit 1;
}
grep -Fq 'ci/toolchain-lock.sh' "$WORKFLOW" || {
  echo 'ERROR: shell-only toolchain lock parser is not covered by CI syntax checks' >&2; exit 1;
}
grep -Fq 'bash tests/ci/check-toolchain-bootstrap.sh' "$WORKFLOW" || {
  echo 'ERROR: Python-free bootstrap regression test is not executed by CI' >&2; exit 1;
}
grep -Fq 'ADDON_HASH_MODE="${ADDON_HASH_MODE:-auto}"' "$ASSEMBLY" || {
  echo 'ERROR: addon hash mode does not auto-select bootstrap/release' >&2; exit 1;
}
grep -Fq 'PRESERVE_SENTINEL="$HOME/.vscode-server/' "$ASSEMBLY" || {
  echo 'ERROR: user-state preservation sentinel is not initialized' >&2; exit 1;
}
grep -Fq "server=payload/'server'" "$PACKAGING" || {
  echo 'ERROR: packaging validator does not bind the staged server root' >&2; exit 1;
}
grep -Fq 'addon-output-hashes.json' "$ASSEMBLY" || {
  echo 'ERROR: bootstrap addon hashes are not emitted' >&2; exit 1;
}
grep -Fq 'cmp --silent "$first_dir/addon-output-hashes.json"' "$WORKFLOW" || {
  echo 'ERROR: independent builds do not compare addon hash reports' >&2; exit 1;
}
grep -Fq 'release/addon-output-hashes.json' "$WORKFLOW" || {
  echo 'ERROR: addon hash report is not uploaded with the package' >&2; exit 1;
}
if grep -Fq 'ALLOW_UNPINNED_ADDON_SHA256' "$ASSEMBLY" "$PACKAGING"; then
  echo 'ERROR: legacy unpinned-addon bypass remains' >&2
  exit 1
fi
verify_lock_line="$(grep -nF 'vscode_bionic_verify_toolchain_lock "$TOOLCHAIN_LOCK"' "$ASSEMBLY" | cut -d: -f1)"
path_guard_line="$(grep -nF 'vscode_bionic_guard_paths "$ROOT" "$TERMUX_SYSTEM_PREFIX" "$TMPDIR"' "$ASSEMBLY" | cut -d: -f1)"
tmpdir_create_line="$(grep -nF 'mkdir -p "$TMPDIR"' "$ASSEMBLY" | cut -d: -f1)"
[[ -n "$verify_lock_line" && "$verify_lock_line" -lt "$guard_line" && "$verify_lock_line" -lt "$pkg_update_line" ]] || { echo 'ERROR: full lock integrity check must precede container and package operations' >&2; exit 1; }
[[ -n "$path_guard_line" && -n "$tmpdir_create_line" && "$path_guard_line" -lt "$tmpdir_create_line" && "$tmpdir_create_line" -lt "$pkg_update_line" ]] || { echo 'ERROR: TMPDIR must be validated before it is created or package operations begin' >&2; exit 1; }
image_env_count="$(grep -Fc -- '--env TERMUX_IMAGE="$TERMUX_IMAGE"' "$WORKFLOW")"
[[ "$image_env_count" -eq 2 ]] || { echo "ERROR: TERMUX_IMAGE must be explicitly passed to both Docker builds (found $image_env_count)" >&2; exit 1; }
image_arg_count="$(grep -Fc -- "' _ \"\$TERMUX_IMAGE\"" "$WORKFLOW")"
image_restore_count="$(grep -Fc -- 'TERMUX_IMAGE="$1"' "$WORKFLOW")"
[[ "$image_arg_count" -eq 2 && "$image_restore_count" -eq 2 ]] || {
  echo "ERROR: both Docker login shells must restore TERMUX_IMAGE from the explicit positional argument (args=$image_arg_count restores=$image_restore_count)" >&2
  exit 1
}
grep -Fq 'COPILOT_TGREP_X64="$PAYLOAD/server/node_modules/@microsoft/copilot-sdk-linux-arm64/tgrep/bin/linux-x64/tgrep"' "$ASSEMBLY" || {
  echo 'ERROR: ARM64 Copilot SDK x64 binary exclusion is missing' >&2; exit 1;
}
grep -Fq 'readelf -h "$COPILOT_TGREP_X64"' "$ASSEMBLY" || {
  echo 'ERROR: x64 binary architecture is not verified before removal' >&2; exit 1;
}
grep -Fq 'rm -f "$COPILOT_TGREP_X64"' "$ASSEMBLY" || {
  echo 'ERROR: non-target tgrep binary is not removed' >&2; exit 1;
}
grep -Fq "Machine:.*X86-64" "$ASSEMBLY" || {
  echo 'ERROR: x64 machine check is missing' >&2; exit 1;
}
printf '%s\n' 'PASS: submodule, Rust std pin, container guard, bootstrap/release, packaging, sentinel and hash-report contracts'
