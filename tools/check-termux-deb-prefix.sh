#!/usr/bin/env bash
set -Eeuo pipefail

PACKAGE="${1:?usage: check-termux-deb-prefix.sh PACKAGE.deb}"
command -v dpkg-deb >/dev/null 2>&1 || { echo 'dpkg-deb is required' >&2; exit 1; }
command -v tar >/dev/null 2>&1 || { echo 'tar is required' >&2; exit 1; }
[[ -f "$PACKAGE" ]] || { echo "package not found: $PACKAGE" >&2; exit 1; }

dpkg-deb --fsys-tarfile "$PACKAGE" | tar -tf - | while IFS= read -r path; do
  case "$path" in
    ./|./data|./data/|./data/data|./data/data/|./data/data/com.termux|./data/data/com.termux/|./data/data/com.termux/files|./data/data/com.termux/files/|./data/data/com.termux/files/usr|./data/data/com.termux/files/usr/|./data/data/com.termux/files/usr/*) ;;
    *)
      printf 'ERROR: package contains a path outside the Termux prefix: %s\n' "$path" >&2
      exit 1
      ;;
  esac
done
printf 'TERMUX_PREFIX_LAYOUT_OK %s\n' "$PACKAGE"
