#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT
PREFIX="$TMP/prefix"
PKGROOT="$PREFIX/lib/vscode-server-bionic"
COMMIT='661626d0e72f97806550790a98fb87116c9db825'
COMMIT_149='fd90a6deb021003d28f232fd2199a70348aa3d28'
mkdir -p "$PKGROOT/runtime/bin" "$PKGROOT/.vscode-server/bin/$COMMIT" "$PKGROOT/.vscode-server/bin/$COMMIT_149" "$PREFIX/bin"
cat > "$PKGROOT/runtime/bin/node" <<'NODE'
#!/bin/sh
case "$1" in
  --version) printf '%s\n' 'v24.22.3' ;;
  -p)
    case "$2" in
      process.platform) printf '%s\n' linux ;;
      process.env.VSCODE_AGENT_FOLDER) printf '%s\n' "$VSCODE_AGENT_FOLDER" ;;
      *) exit 2 ;;
    esac
    ;;
  *) exit 2 ;;
esac
NODE
cat > "$PKGROOT/.vscode-server/bin/$COMMIT/node" <<'NODEWRAPPER'
#!/bin/sh
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
ROOT="$PREFIX/lib/vscode-server-bionic"
export PATH="$PREFIX/bin:$PATH"
export VSCODE_AGENT_FOLDER="$ROOT/.vscode-server"
exec "$ROOT/runtime/bin/node" "$@"
NODEWRAPPER
cp "$PKGROOT/.vscode-server/bin/$COMMIT/node" "$PKGROOT/.vscode-server/bin/$COMMIT_149/node"
chmod 0755 "$PKGROOT/runtime/bin/node" "$PKGROOT/.vscode-server/bin/$COMMIT/node" "$PKGROOT/.vscode-server/bin/$COMMIT_149/node"
cat > "$PREFIX/bin/getconf" <<'GETCONF'
#!/bin/sh
printf '%s\n' 64
GETCONF
chmod 0755 "$PREFIX/bin/getconf"
mkdir -p "$PKGROOT/.vscode-server/bin/$COMMIT/out"
printf '%s\n' '/* fixture */' > "$PKGROOT/.vscode-server/bin/$COMMIT/out/server-main.js"
mkdir -p "$PKGROOT/.vscode-server/bin/$COMMIT_149/out"
printf '%s\n' '/* fixture */' > "$PKGROOT/.vscode-server/bin/$COMMIT_149/out/server-main.js"
printf '#!/bin/sh\nexit 0\n' > "$PREFIX/bin/code-server-bionic"
chmod 0755 "$PREFIX/bin/code-server-bionic"
sed -e "s/@SERVER_COMMIT@/$COMMIT/g" -e "s/@SERVER_COMMITS@/$COMMIT $COMMIT_149/g" -e 's/@NODE_VERSION@/24.22.3/g' "$ROOT/packaging/termux/postinst" > "$TMP/postinst"
PATH="/usr/bin:/bin" PREFIX="$PREFIX" /bin/sh "$TMP/postinst"
[[ -x "$PREFIX/bin/code-server-bionic" ]]
mkdir -p "$TMP/no-getconf"
for cmd in mkdir chmod; do ln -s "$(command -v "$cmd")" "$TMP/no-getconf/$cmd"; done
rm -f "$PREFIX/bin/getconf"
if PATH="$TMP/no-getconf" PREFIX="$PREFIX" /bin/sh "$TMP/postinst" >"$TMP/no-getconf.out" 2>&1; then
  echo 'FAIL: postinst accepted a missing getconf utility' >&2; exit 1
fi
grep -q 'getconf is required' "$TMP/no-getconf.out"
cat > "$PREFIX/bin/getconf" <<'GETCONF32'
#!/bin/sh
printf '%s\n' 32
GETCONF32
chmod 0755 "$PREFIX/bin/getconf"
if PATH="/usr/bin:/bin" PREFIX="$PREFIX" /bin/sh "$TMP/postinst" >"$TMP/wrong-bitness.out" 2>&1; then
  echo 'FAIL: postinst accepted getconf LONG_BIT=32' >&2; exit 1
fi
grep -q 'getconf LONG_BIT must report 64' "$TMP/wrong-bitness.out"
printf '%s\n' 'PASS: package postinst requires getconf and verifies LONG_BIT=64'
