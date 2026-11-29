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
printf '%s\n' 'PASS: submodule, Rust std pin, container guard, bootstrap/release, packaging, sentinel and hash-report contracts'
