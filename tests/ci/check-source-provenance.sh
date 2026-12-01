#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
HELPER="$ROOT/ci/source-provenance.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/bionic-source-provenance.XXXXXXXX")"
trap 'rm -rf -- "$TMP"' EXIT
mkdir -p "$TMP/no-git"
COMMIT=0123456789abcdef0123456789abcdef01234567

# CI identity resolution must work in the bootstrap image before Git is installed.
actual="$(PATH="$TMP/no-git" BIONIC_SOURCE_COMMIT="$COMMIT" BIONIC_SOURCE_WORKTREE_CLEAN=true "$BASH" -c 'source "$1"; vscode_bionic_resolve_source_commit /workspace' _ "$HELPER")"
[[ "$actual" == "$COMMIT" ]] || { echo 'ERROR: supplied commit identity was not preserved' >&2; exit 1; }

if PATH="$TMP/no-git" BIONIC_SOURCE_COMMIT=not-a-commit BIONIC_SOURCE_WORKTREE_CLEAN=true "$BASH" -c 'source "$1"; vscode_bionic_resolve_source_commit /workspace' _ "$HELPER" >/dev/null 2>&1; then
  echo 'ERROR: malformed supplied commit was accepted' >&2; exit 1
fi
if PATH="$TMP/no-git" BIONIC_SOURCE_COMMIT="$COMMIT" BIONIC_SOURCE_WORKTREE_CLEAN=false "$BASH" -c 'source "$1"; vscode_bionic_resolve_source_commit /workspace' _ "$HELPER" >/dev/null 2>&1; then
  echo 'ERROR: unverified dirty source assertion was accepted' >&2; exit 1
fi
if PATH="$TMP/no-git" "$BASH" -c 'source "$1"; vscode_bionic_resolve_source_commit /workspace' _ "$HELPER" >/dev/null 2>&1; then
  echo 'ERROR: missing Git and missing external identity were accepted' >&2; exit 1
fi

# Local fallback still requires a real clean checkout and rejects dirty files.
mkdir -p "$TMP/repo"
git -C "$TMP/repo" init -q
git -C "$TMP/repo" config user.name 'Bionic test'
git -C "$TMP/repo" config user.email 'bionic-test@example.invalid'
printf 'fixture\n' > "$TMP/repo/source.txt"
git -C "$TMP/repo" add source.txt
git -C "$TMP/repo" commit -qm 'fixture'
expected="$(git -C "$TMP/repo" rev-parse HEAD)"
actual="$(env -u BIONIC_SOURCE_COMMIT -u BIONIC_SOURCE_WORKTREE_CLEAN "$BASH" -c 'source "$1"; vscode_bionic_resolve_source_commit "$2"' _ "$HELPER" "$TMP/repo")"
[[ "$actual" == "$expected" ]] || { echo 'ERROR: local Git fallback returned the wrong commit' >&2; exit 1; }
printf 'dirty\n' >> "$TMP/repo/source.txt"
if env -u BIONIC_SOURCE_COMMIT -u BIONIC_SOURCE_WORKTREE_CLEAN "$BASH" -c 'source "$1"; vscode_bionic_resolve_source_commit "$2"' _ "$HELPER" "$TMP/repo" >/dev/null 2>&1; then
  echo 'ERROR: dirty local checkout was accepted' >&2; exit 1
fi
printf '%s\n' 'PASS: provenance works without Git in bootstrap, validates external identity, and retains clean-Git fallback'
