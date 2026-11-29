#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

make_package() {
  local name="$1" path="$2"
  local root="$TMP/$name-root"
  mkdir -p "$root/DEBIAN" "$(dirname "$root/$path")" "$TMP/out"
  chmod 0755 "$root/DEBIAN"
  cat > "$root/DEBIAN/control" <<CONTROL
Package: $name
Version: 1.0
Architecture: aarch64
Maintainer: Test
Description: synthetic package layout test
CONTROL
  printf 'layout-test\n' > "$root/$path"
  dpkg-deb --root-owner-group --build "$root" "$TMP/out/$name.deb" >/dev/null
}

make_package termux-layout-good data/data/com.termux/files/usr/bin/layout-test
bash "$ROOT/tools/check-termux-deb-prefix.sh" "$TMP/out/termux-layout-good.deb" >/dev/null

make_package termux-layout-bad bin/layout-test
if bash "$ROOT/tools/check-termux-deb-prefix.sh" "$TMP/out/termux-layout-bad.deb" >/dev/null 2>&1; then
  echo 'ERROR: package with an FHS /bin path was accepted' >&2
  exit 1
fi
printf 'PASS: Termux .deb payload is confined to /data/data/com.termux/files/usr\n'
