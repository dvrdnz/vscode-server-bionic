#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="${1:?usage: check-bionic-elf.sh PAYLOAD_ROOT}"
[[ -d "$ROOT" ]] || { echo "ERROR: payload root is not a directory: $ROOT" >&2; exit 1; }
command -v od >/dev/null 2>&1 || { echo 'ERROR: od is required for ELF inspection' >&2; exit 1; }
command -v readelf >/dev/null 2>&1 || { echo 'ERROR: readelf is required for ELF inspection' >&2; exit 1; }
command -v realpath >/dev/null 2>&1 || { echo 'ERROR: realpath is required for symlink inspection' >&2; exit 1; }
ROOT_REAL="$(realpath -e -- "$ROOT")"
while IFS= read -r -d '' link; do
  resolved="$(realpath -e -- "$link")" || { echo "ERROR: broken payload symlink: $link" >&2; exit 1; }
  case "$resolved" in
    "$ROOT_REAL"|"$ROOT_REAL"/*) ;;
    *) echo "ERROR: payload symlink escapes payload root: $link -> $resolved" >&2; exit 1 ;;
  esac
done < <(find "$ROOT_REAL" -type l -print0)

count=0
while IFS= read -r -d '' elf; do
  magic="$(od -An -tx1 -N4 "$elf" | tr -d ' \n')"
  [[ "$magic" == '7f454c46' ]] || continue
  count=$((count + 1))
  header="$(readelf -h "$elf")" || { echo "ERROR: unreadable ELF header: $elf" >&2; exit 1; }
  grep -q 'Class:.*ELF64' <<<"$header" || { echo "ERROR: non-ELF64 binary found: $elf" >&2; exit 1; }
  grep -q 'Machine:.*AArch64' <<<"$header" || { echo "ERROR: non-AArch64 binary found: $elf" >&2; exit 1; }
  interpreter="$(readelf -l "$elf" 2>/dev/null | sed -n 's/.*Requesting program interpreter: \([^]]*\)\].*/\1/p')"
  if [[ -n "$interpreter" && "$interpreter" != '/system/bin/linker64' ]]; then
    echo "ERROR: non-Bionic ELF interpreter ($interpreter) found in $elf" >&2; exit 1
  fi
  version_info="$(readelf --version-info "$elf" 2>&1)" || { echo "ERROR: cannot read ELF version information: $elf" >&2; exit 1; }
  if grep -q 'GLIBC_' <<<"$version_info"; then
    echo "ERROR: glibc symbol version found in $elf" >&2; exit 1
  fi
  dynamic="$(readelf -d "$elf" 2>&1)" || { echo "ERROR: cannot read ELF dynamic section: $elf" >&2; exit 1; }
  if grep -E 'libc\.so\.6|libm\.so\.6|libdl\.so\.2|libpthread\.so\.0|librt\.so\.1|libresolv\.so\.2|libutil\.so\.1|libanl\.so\.1|libnsl\.so\.1|libcrypt\.so\.1|libstdc\+\+\.so\.6|libc\.musl-|ld-linux|ld-musl' <<<"$dynamic" >/dev/null; then
    echo "ERROR: non-Bionic runtime dependency found in $elf" >&2; exit 1
  fi
  printf 'ELF_OK %s\n' "$elf"
done < <(find "$ROOT" -type f -print0)

[[ "$count" -gt 0 ]] || { echo "ERROR: no ELF files found under payload root: $ROOT" >&2; exit 1; }
printf 'PASS: %d ELF files are ELF64 AArch64 and have no detected glibc ABI dependency\n' "$count"
