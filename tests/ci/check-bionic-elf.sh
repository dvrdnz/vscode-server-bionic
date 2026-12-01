#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/payload" "$TMP/bin"
python3 - "$TMP/payload/test.elf" <<'PY'
import pathlib,struct,sys
h=bytearray(64); h[:4]=b'\x7fELF'; h[4]=2; h[5]=1; struct.pack_into('<H',h,18,183); pathlib.Path(sys.argv[1]).write_bytes(h)
PY
cat > "$TMP/bin/readelf" <<'FAKE'
#!/usr/bin/env bash
case "$1" in
  -h) printf '  Class: ELF64\n  Machine: AArch64\n' ;;
  -l) if [[ "${FAKE_ELF_MODE:-ok}" == interpreter ]]; then printf '      [Requesting program interpreter: /lib/ld-linux-aarch64.so.1]\n'; else printf '      [Requesting program interpreter: /system/bin/linker64]\n'; fi ;;
  --version-info) if [[ "${FAKE_ELF_MODE:-ok}" == glibc ]]; then printf '  Name: GLIBC_2.17\n'; else printf 'No version information found.\n'; fi ;;
  -d) if [[ "${FAKE_ELF_MODE:-ok}" == soname ]]; then printf ' 0x00000001 (NEEDED) Shared library: [libc.so.6]\n'; elif [[ "${FAKE_ELF_MODE:-ok}" == musl ]]; then printf ' 0x00000001 (NEEDED) Shared library: [libc.musl-aarch64.so.1]\n'; else printf 'There is no dynamic section in this file.\n'; fi ;;
  *) exit 2 ;;
esac
FAKE
chmod 0755 "$TMP/bin/readelf"
PATH="$TMP/bin:$PATH" bash "$ROOT/ci/check-bionic-elf.sh" "$TMP/payload" >/dev/null
echo 'PASS: AArch64/Bionic ELF fixture accepted'
ln -s /etc/passwd "$TMP/payload/escaping-link"
if PATH="$TMP/bin:$PATH" bash "$ROOT/ci/check-bionic-elf.sh" "$TMP/payload" >"$TMP/out" 2>&1; then
  echo 'FAIL: ELF audit accepted a symlink outside the payload root' >&2; exit 1
fi
grep -q 'payload symlink escapes payload root' "$TMP/out"
echo 'PASS: ELF audit rejects symlinks outside the payload root'
rm -f "$TMP/payload/escaping-link"
ln -s test.elf "$TMP/payload/internal-link"
PATH="$TMP/bin:$PATH" bash "$ROOT/ci/check-bionic-elf.sh" "$TMP/payload" >/dev/null
rm -f "$TMP/payload/internal-link"
echo 'PASS: ELF audit accepts an internal payload symlink'
for mode in glibc soname interpreter musl; do
  if PATH="$TMP/bin:$PATH" FAKE_ELF_MODE="$mode" bash "$ROOT/ci/check-bionic-elf.sh" "$TMP/payload" >"$TMP/out" 2>&1; then
    echo "FAIL: ELF audit accepted $mode" >&2; exit 1
  fi
  case "$mode" in
    glibc) grep -q 'glibc symbol version' "$TMP/out" ;;
    soname|musl) grep -q 'non-Bionic runtime dependency' "$TMP/out" ;;
    interpreter) grep -q 'non-Bionic ELF interpreter' "$TMP/out" ;;
  esac
  echo "PASS: ELF audit rejects $mode"
done
FAKE="$TMP/bin/readelf"
cat > "$FAKE" <<'FAKEARCH'
#!/usr/bin/env bash
case "$1" in
  -h) printf '  Class: ELF64\n  Machine: Advanced Micro Devices X86-64\n' ;;
  *) exit 0 ;;
esac
FAKEARCH
chmod 0755 "$FAKE"
if PATH="$TMP/bin:$PATH" bash "$ROOT/ci/check-bionic-elf.sh" "$TMP/payload" >"$TMP/out" 2>&1; then
  echo 'FAIL: ELF audit accepted x86-64' >&2; exit 1
fi
grep -q 'non-AArch64' "$TMP/out"
echo 'PASS: ELF audit rejects wrong architecture'
