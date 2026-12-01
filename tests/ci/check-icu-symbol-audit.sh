#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
mkdir -p "$TMP/clean" "$TMP/legacy"
printf '%s\n' 'clean payload' > "$TMP/clean/file.txt"
python3 "$ROOT/ci/audit-icu-symbols.py" "$TMP/clean" > "$TMP/clean.out"
grep -q 'ICU_LEGACY_REFERENCE_NONE' "$TMP/clean.out"
printf '%s\n' 'u_hasBinaryProperty_60 bionic-icu' > "$TMP/legacy/suspect.bin"
python3 "$ROOT/ci/audit-icu-symbols.py" "$TMP/legacy" > "$TMP/legacy.out"
grep -q 'u_hasBinaryProperty_60' "$TMP/legacy.out"
grep -q 'bionic-icu diagnostic string' "$TMP/legacy.out"
if python3 "$ROOT/ci/audit-icu-symbols.py" "$TMP/legacy" --require-no-icu60 >/dev/null 2>&1; then
  echo 'ERROR: strict ICU-60 scan accepted a legacy reference' >&2; exit 1
fi
printf '%s\n' 'PASS: ICU-60 and bionic-icu references are detected and strict mode rejects them'
