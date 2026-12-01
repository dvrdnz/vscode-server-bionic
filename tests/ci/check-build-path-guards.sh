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

vscode_bionic_guard_paths "$ROOT" "$PREFIX" "$PREFIX/tmp" "$PREFIX/tmp/work" "$PREFIX/tmp/work/stage" "$PREFIX/tmp/out" >/dev/null

# WORK_DIR is recursively deleted before assembly. It must not be TMPDIR or
# an ancestor of TMPDIR, even when OUT_DIR is a safe sibling.
if vscode_bionic_guard_paths "$ROOT" "$PREFIX" "$PREFIX/tmp/work" "$PREFIX/tmp/work" "$PREFIX/tmp/work/stage" "$PREFIX/tmp/out" >/dev/null 2>&1; then
  echo 'ERROR: WORK_DIR equal to TMPDIR was accepted' >&2; exit 1
fi
if vscode_bionic_guard_paths "$ROOT" "$PREFIX" "$PREFIX/tmp/work/tmp" "$PREFIX/tmp/work" "$PREFIX/tmp/work/stage" "$PREFIX/tmp/out" >/dev/null 2>&1; then
  echo 'ERROR: WORK_DIR containing TMPDIR was accepted' >&2; exit 1
fi

rejects() {
  local path="$1"
  if vscode_bionic_guard_paths "$ROOT" "$PREFIX" "$PREFIX/tmp" "$path" "$path/stage" "$PREFIX/tmp/out" >/dev/null 2>&1; then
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
if vscode_bionic_guard_paths "$TMP/source-root" "$TMP/source-root" "$TMP/source-root/tmp" "$TMP/source-root/tmp/work" "$TMP/source-root/tmp/work/stage" "$TMP/source-root/tmp/out" >/dev/null 2>&1; then
  echo 'ERROR: build path containing the source tree was accepted' >&2
  exit 1
fi

ln -s /etc "$PREFIX/tmp/escape"
if vscode_bionic_guard_paths "$ROOT" "$PREFIX" "$PREFIX/tmp/escape" "$PREFIX/tmp/work" "$PREFIX/tmp/work/stage" "$PREFIX/tmp/out" >/dev/null 2>&1; then
  echo "ERROR: symlink-escaped TMPDIR was accepted" >&2; exit 1
fi
if vscode_bionic_guard_paths "$ROOT" "$PREFIX" /tmp "$PREFIX/tmp/work" "$PREFIX/tmp/work/stage" "$PREFIX/tmp/out" >/dev/null 2>&1; then
  echo "ERROR: external TMPDIR was accepted" >&2; exit 1
fi
printf "%s\n" "PASS: TMPDIR and build paths stay isolated; WORK_DIR cannot delete TMPDIR; system/source paths and symlink escapes are rejected"
