#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "$ROOT/ci/build-path-guards.sh"
TMP_ROOT="${TMPDIR:-}"
if [[ -z "$TMP_ROOT" && -n "${PREFIX:-}" && -d "$PREFIX/tmp" && -w "$PREFIX/tmp" ]]; then
  TMP_ROOT="$PREFIX/tmp"
fi
: "${TMP_ROOT:=/tmp}"
TMP="$(mktemp -d "$TMP_ROOT/vscode-bionic-guard-test.XXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT
PREFIX="$TMP/prefix"
mkdir -p "$PREFIX/tmp"

vscode_bionic_guard_paths "$ROOT" "$PREFIX" "$PREFIX/tmp/work" "$PREFIX/tmp/work/stage" "$PREFIX/tmp/out" >/dev/null

rejects() {
  local path="$1"
  if vscode_bionic_guard_paths "$ROOT" "$PREFIX" "$path" "$path/stage" "$PREFIX/tmp/out" >/dev/null 2>&1; then
    printf 'ERROR: unsafe build path accepted: %s\n' "$path" >&2
    exit 1
  fi
}
rejects /usr/local/vscode-build
rejects /root/tmp-build
rejects /etc/vscode-build
rejects /tmp/vscode-build
rejects /tmp
rejects "$ROOT"

mkdir -p "$TMP/source-root"
if vscode_bionic_guard_paths "$TMP/source-root" "$TMP/source-root" "$TMP/source-root/tmp/work" "$TMP/source-root/tmp/work/stage" "$TMP/source-root/tmp/out" >/dev/null 2>&1; then
  echo 'ERROR: build path containing the source tree was accepted' >&2
  exit 1
fi

ln -s /etc "$PREFIX/tmp/escape"
rejects "$PREFIX/tmp/escape/build"
printf '%s\n' 'PASS: build path guard accepts only isolated PREFIX/tmp paths and rejects system/source paths and symlink escapes'
