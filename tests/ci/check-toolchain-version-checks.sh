#!/usr/bin/env bash
set -Eeuo pipefail

# Regression test for the Termux toolchain version checks.
#
# The published Termux clang package (clang 21.1.8-3, aarch64) prints
#
#   clang version 21.1.8
#
# as the first line of "clang --version". That banner is the fixture of this
# test. The same binary also embeds the AOSP base version string of the
# Android toolchain:
#
#   Android (13989888, +pgo, +bolt, +lto, +mlgo, based on r563880c) clang version 21.0.0 (...)
#
# That string is not the banner, but it shows that a banner can carry the
# build identity in front of the version. The version is therefore read by
# pattern and never by field index.

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ASSEMBLY="$ROOT/ci/assemble-termux-runtime.sh"
BUILDER="$ROOT/ci/build-termux-native-addons.sh"
BOOTSTRAP="$ROOT/ci/termux-toolchain-bootstrap.sh"
LOCK="$ROOT/ci/toolchain.lock.json"
LOCK_SH="$ROOT/ci/toolchain-lock.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

failures=0
failed() { printf 'ERROR: %s\n' "$*" >&2; failures=$((failures + 1)); }

TERMUX_CLANG_BANNER='clang version 21.1.8'
ANDROID_CLANG_BANNER='Android (13989888, +pgo, +bolt, +lto, +mlgo, based on r563880c) clang version 21.0.0 (https://android.googlesource.com/toolchain/llvm-project 5e96669f06077099aa41290cdb4c5e6fa0f59349)'

extract_function() {
  local name="$1"
  awk -v name="$name" '
    $0 == name "() {" { inside = 1 }
    inside { print }
    inside && $0 == "}" { exit }
  ' "$BOOTSTRAP"
}

if [[ -z "$(extract_function vscode_bionic_tool_banner_version)" ]]; then
  failed "the shared bootstrap does not define vscode_bionic_tool_banner_version()"
fi
if (( failures > 0 )); then exit 1; fi

extract_function vscode_bionic_tool_banner_version > "$TMP/tool_banner_version.sh"

banner_version() {
  bash -c 'source "$1"; printf "%s\n" "$2" | vscode_bionic_tool_banner_version' _ "$TMP/tool_banner_version.sh" "$1"
}

check_version() {
  local description="$1" banner="$2" expected="$3" actual
  actual="$(banner_version "$banner")"
  if [[ "$actual" != "$expected" ]]; then
    failed "$description: expected '$expected', got '$actual'"
    return 1
  fi
  printf 'PASS: %s\n' "$description"
  return 0
}

check_version "the published Termux clang banner yields its version" "$TERMUX_CLANG_BANNER" "21.1.8"
check_version "a banner with the Android build identity yields its version" "$ANDROID_CLANG_BANNER" "21.0.0"
check_version "a plain Linux banner yields its version" "Ubuntu clang version 17.0.6" "17.0.6"
check_version "a cmake banner yields its version" "cmake version 4.5.1" "4.5.1"

if [[ -n "$(banner_version "not a version banner")" ]]; then
  failed "a banner without a version must not produce a version"
else
  printf 'PASS: a banner without a version fails closed\n'
fi

# The historical field extraction must be shown to be wrong for a banner
# that carries the build identity, so that the regression cannot come back
# unnoticed.
legacy_field="$(printf '%s\n' "$ANDROID_CLANG_BANNER" | awk 'NR==1 {print $3}')"
if [[ "$legacy_field" == "21.0.0" ]]; then
  failed "the legacy field extraction unexpectedly yields the version"
else
  printf 'PASS: the legacy field extraction yields '$legacy_field' instead of the version\n'
fi

# Both build paths must invoke the same implementation for the clang package
# version, banner, Rust target, and Node artifact checks.
grep -Fq 'vscode_bionic_bootstrap_termux_toolchain "$ROOT" "$TERMUX_SYSTEM_PREFIX" "$TOOLCHAIN_LOCK"' "$ASSEMBLY" || \
  failed "the assembly script does not invoke the shared toolchain bootstrap"
grep -Fq 'vscode_bionic_bootstrap_termux_toolchain "$ROOT" "$PREFIX" "$LOCK"' "$BUILDER" || \
  failed "the standalone builder does not invoke the shared toolchain bootstrap"
grep -Fq 'dpkg-query -W -f='"'"'${Version}'"'"' clang' "$BOOTSTRAP" || \
  failed "the shared bootstrap does not verify the installed clang package version"
grep -Fq 'vscode_bionic_tool_banner_version' "$BOOTSTRAP" || \
  failed "the shared bootstrap does not parse the clang version banner"
grep -Fq 'rustc --print target-libdir --target aarch64-linux-android' "$BOOTSTRAP" || \
  failed "the shared bootstrap does not verify the Rust Android target"
grep -Fq 'runtime/manifest/runtime.json' "$BOOTSTRAP" || \
  failed "the shared bootstrap does not verify the pinned Node binary"

# Both versions are pinned in the toolchain lock, and the lock digest matches.
pinned_clang="$(python3 -c "import json;print(json.load(open('$LOCK'))['build_tools']['clang'])")"
pinned_banner="$(python3 -c "import json;print(json.load(open('$LOCK'))['build_tools']['clang_banner_version'])")"
[[ -n "$pinned_clang" ]] || failed "the toolchain lock does not pin the clang version"
[[ -n "$pinned_banner" ]] || failed "the toolchain lock does not pin the clang banner version"
[[ "$pinned_banner" == "21.1.8" ]] || failed "the pinned clang banner version is not the published Termux value 21.1.8"
[[ "$pinned_banner" == "$pinned_clang" ]] || failed "the pinned clang banner version and the pinned clang package version disagree"
actual_digest="$(sha256sum "$LOCK" | awk '{print $1}')"
expected_digest="$(grep -oE "VSCODE_BIONIC_TOOLCHAIN_LOCK_SHA256='[0-9a-f]{64}'" "$LOCK_SH" | cut -d"'" -f2)"
[[ "$actual_digest" == "$expected_digest" ]] || failed "the toolchain lock digest does not match the lock file"

if (( failures > 0 )); then
  printf 'FAIL: %d toolchain version check(s) failed\n' "$failures" >&2
  exit 1
fi
printf '%s\n' 'PASS: the Termux toolchain version checks read the banner version instead of a fixed field'
