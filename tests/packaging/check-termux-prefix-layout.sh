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

# The installed node wrapper must keep server state separate from ~/.vscode-server.
grep -Fq 'VSCODE_AGENT_FOLDER="$ROOT/.vscode-server"' "$ROOT/packaging/termux/server-node"
echo 'PASS: package Node wrapper isolates VSCODE_AGENT_FOLDER under the package root'

# The node wrapper must not force a nonexistent krb5.conf, and must preserve an explicit override.
TEST_PREFIX="$TMP/wrapper-prefix"
mkdir -p "$TEST_PREFIX/lib/vscode-server-bionic/runtime/bin" "$TEST_PREFIX/etc" "$TEST_PREFIX/home"
cat > "$TEST_PREFIX/lib/vscode-server-bionic/runtime/bin/node" <<'FAKENODE'
#!/usr/bin/env bash
printf 'KRB5_CONFIG=%s\n' "${KRB5_CONFIG-<unset>}"
printf 'VSCODE_AGENT_FOLDER=%s\n' "$VSCODE_AGENT_FOLDER"
printf 'NODE_OPTIONS=%s\n' "${NODE_OPTIONS-}"
FAKENODE
chmod 0755 "$TEST_PREFIX/lib/vscode-server-bionic/runtime/bin/node"
WRAPPER="$TEST_PREFIX/server-node"
cp "$ROOT/packaging/termux/server-node" "$WRAPPER"
NO_CONFIG_OUTPUT="$(env -u KRB5_CONFIG PREFIX="$TEST_PREFIX" HOME="$TEST_PREFIX/home" bash "$WRAPPER")"
grep -Fq 'KRB5_CONFIG=<unset>' <<<"$NO_CONFIG_OUTPUT"
grep -Fq "VSCODE_AGENT_FOLDER=$TEST_PREFIX/lib/vscode-server-bionic/.vscode-server" <<<"$NO_CONFIG_OUTPUT"
grep -Fq "$TEST_PREFIX/lib/vscode-server-bionic/runtime/bionic-watcher-fallback.cjs" <<<"$NO_CONFIG_OUTPUT"
printf '[libdefaults]\n' > "$TEST_PREFIX/etc/krb5.conf"
CONFIG_OUTPUT="$(env -u KRB5_CONFIG PREFIX="$TEST_PREFIX" HOME="$TEST_PREFIX/home" bash "$WRAPPER")"
grep -Fq "KRB5_CONFIG=$TEST_PREFIX/etc/krb5.conf" <<<"$CONFIG_OUTPUT"
OVERRIDE_OUTPUT="$(KRB5_CONFIG=/custom/krb5.conf PREFIX="$TEST_PREFIX" HOME="$TEST_PREFIX/home" bash "$WRAPPER")"
grep -Fq 'KRB5_CONFIG=/custom/krb5.conf' <<<"$OVERRIDE_OUTPUT"
echo 'PASS: Node wrapper selects an existing krb5.conf only and preserves explicit overrides'

if ! grep -Fq 'bionic-watcher-fallback.cjs' "$ROOT/packaging/termux/server-node"; then
  echo 'ERROR: package Node wrapper does not enable the Bionic watcher fallback' >&2; exit 1
fi

# The package launcher must select either included commit tree and reject
# commits that are not part of this package.
LAUNCHER_PREFIX="$TMP/launcher-prefix"
LAUNCHER_ROOT="$LAUNCHER_PREFIX/lib/vscode-server-bionic"
COMMIT_148='661626d0e72f97806550790a98fb87116c9db825'
COMMIT_149='fd90a6deb021003d28f232fd2199a70348aa3d28'
mkdir -p "$LAUNCHER_ROOT/.vscode-server/bin/$COMMIT_148/out" \
  "$LAUNCHER_ROOT/.vscode-server/bin/$COMMIT_149/out" "$LAUNCHER_PREFIX/bin"
for commit in "$COMMIT_148" "$COMMIT_149"; do
  cat > "$LAUNCHER_ROOT/.vscode-server/bin/$commit/node" <<'NODE'
#!/bin/sh
printf 'SERVER_MAIN=%s\n' "$1"
shift
printf 'SERVER_ARG=%s\n' "$1"
NODE
  chmod 0755 "$LAUNCHER_ROOT/.vscode-server/bin/$commit/node"
  printf '/* %s */\n' "$commit" > "$LAUNCHER_ROOT/.vscode-server/bin/$commit/out/server-main.js"
done
sed -e "s/@SERVER_COMMIT@/$COMMIT_148/g" \
    -e "s/@SERVER_COMMITS@/$COMMIT_148 $COMMIT_149/g" \
    "$ROOT/packaging/termux/code-server-bionic" > "$LAUNCHER_PREFIX/bin/code-server-bionic"
chmod 0755 "$LAUNCHER_PREFIX/bin/code-server-bionic"
DEFAULT_LAUNCH="$(PREFIX="$LAUNCHER_PREFIX" /bin/sh "$LAUNCHER_PREFIX/bin/code-server-bionic" default-arg)"
grep -Fq "$COMMIT_148/out/server-main.js" <<<"$DEFAULT_LAUNCH"
grep -Fq 'SERVER_ARG=default-arg' <<<"$DEFAULT_LAUNCH"
OVERRIDE_LAUNCH="$(VSCODE_SERVER_COMMIT="$COMMIT_149" PREFIX="$LAUNCHER_PREFIX" /bin/sh "$LAUNCHER_PREFIX/bin/code-server-bionic" override-arg)"
grep -Fq "$COMMIT_149/out/server-main.js" <<<"$OVERRIDE_LAUNCH"
grep -Fq 'SERVER_ARG=override-arg' <<<"$OVERRIDE_LAUNCH"
if VSCODE_SERVER_COMMIT=not-packaged PREFIX="$LAUNCHER_PREFIX" /bin/sh "$LAUNCHER_PREFIX/bin/code-server-bionic" >"$TMP/unsupported-commit.out" 2>&1; then
  echo 'ERROR: launcher accepted a commit not included in the package' >&2; exit 1
fi
grep -Fq 'unsupported VSCODE_SERVER_COMMIT' "$TMP/unsupported-commit.out"
echo 'PASS: package launcher selects either commit-specific server tree and rejects unsupported commits'
