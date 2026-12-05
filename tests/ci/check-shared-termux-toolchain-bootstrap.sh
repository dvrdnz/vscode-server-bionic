#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
BOOTSTRAP="$ROOT/ci/termux-toolchain-bootstrap.sh"
ASSEMBLY="$ROOT/ci/assemble-termux-runtime.sh"
BUILDER="$ROOT/ci/build-termux-native-addons.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

bash -n "$BOOTSTRAP"
source "$BOOTSTRAP"

# Exercise the shared repository-version parser without network access.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/apt-cache" <<'MOCK'
#!/usr/bin/env bash
set -Eeuo pipefail
case "$1" in
  policy)
    printf '  Installed: (none)\n  Candidate: 99.0-1\n'
    ;;
  madison)
    printf '%s | 24.22.3 | https://packages.example.invalid stable/main\n' "$2"
    printf '%s | 24.22.2 | https://packages.example.invalid stable/main\n' "$2"
    ;;
  *) exit 2 ;;
esac
MOCK
chmod +x "$TMP/bin/apt-cache"
PATH="$TMP/bin:$PATH"
export PATH

[[ "$(vscode_bionic_termux_candidate_version nodejs-lts)" == 99.0-1 ]] || fail 'candidate version parser changed'
[[ "$(vscode_bionic_termux_published_versions nodejs-lts)" == $'24.22.3\n24.22.2' ]] || fail 'published version parser did not trim madison fields'
vscode_bionic_require_termux_published nodejs-lts 24.22.3 || fail 'published locked package version was rejected'
if vscode_bionic_require_termux_published nodejs-lts 24.22.1 >/dev/null 2>&1; then
  fail 'unpublished locked package version was accepted'
fi

# Shared clang banner parser must handle the actual Termux and Android-prefixed forms.
[[ "$(printf '%s\n' 'clang version 21.1.8' | vscode_bionic_tool_banner_version)" == 21.1.8 ]] || fail 'Termux clang banner parsing failed'
[[ "$(printf '%s\n' 'Android (13989888, +pgo) clang version 21.0.0 (build)' | vscode_bionic_tool_banner_version)" == 21.0.0 ]] || fail 'Android-prefixed clang banner parsing failed'

# Exercise the complete shared bootstrap with a fake APT repository and fake
# installed tools. This verifies package-pin expansion, Rust target checks,
# Node header/hash verification and the assembly-only extra pin without any
# network access or changes to the host package manager.
MOCK_ROOT="$TMP/source"
MOCK_PREFIX="$TMP/prefix"
MOCK_BIN="$TMP/mock-bin"
MOCK_RUST_LIBDIR="$TMP/rust-android-libs"
REAL_PYTHON3="$(command -v python3)"
mkdir -p "$MOCK_ROOT/ci" "$MOCK_ROOT/runtime/manifest" "$MOCK_PREFIX/bin" \
  "$MOCK_PREFIX/include/node" "$MOCK_BIN" \
  "$MOCK_RUST_LIBDIR"
cp "$ROOT/ci/toolchain.lock.json" "$MOCK_ROOT/ci/toolchain.lock.json"
cp "$ROOT/ci/toolchain-lock.sh" "$MOCK_ROOT/ci/toolchain-lock.sh"
touch "$MOCK_RUST_LIBDIR/libstd-mock.rlib" "$MOCK_RUST_LIBDIR/libcore-mock.rlib" \
  "$MOCK_RUST_LIBDIR/liballoc-mock.rlib"
printf '%s\n' '#!/usr/bin/env bash' '[[ "${1:-}" == --version ]] && { printf "v24.22.3\n"; exit 0; }' 'exit 0' > "$MOCK_PREFIX/bin/node"
chmod +x "$MOCK_PREFIX/bin/node"
touch "$MOCK_PREFIX/include/node/config.gypi"
MOCK_NODE_SHA="$(sha256sum "$MOCK_PREFIX/bin/node" | awk '{print $1}')"
printf '%s\n' 'fixture nodejs-lts package bytes' > "$TMP/nodejs-lts_24.22.3_aarch64.deb"
MOCK_NODE_DEB_SHA="$(sha256sum "$TMP/nodejs-lts_24.22.3_aarch64.deb" | awk '{print $1}')"
cat > "$MOCK_ROOT/runtime/manifest/runtime.json" <<JSON
{
  "runtime": {
    "version": "24.22.3",
    "architecture": "aarch64",
    "sha256": "$MOCK_NODE_SHA",
    "source": {
      "type": "termux-package",
      "repository": "https://packages-cf.termux.dev/apt/termux-main",
      "download_mirror": "https://termux.librehat.com/apt/termux-main",
      "suite": "stable/main",
      "package": "nodejs-lts",
      "package_version": "24.22.3",
      "package_architecture": "aarch64",
      "package_file": "pool/main/n/nodejs-lts/nodejs-lts_24.22.3_aarch64.deb",
      "package_sha256": "$MOCK_NODE_DEB_SHA"
    }
  }
}
JSON

cat > "$MOCK_BIN/apt-get" <<'MOCK'
#!/usr/bin/env bash
printf 'ARG:%q\n' "$@" >> "$MOCK_APT_LOG"
exit 0
MOCK
cat > "$MOCK_BIN/apt-cache" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  policy) printf '  Candidate: 999.0-1\n' ;;
  madison)
    case "$2" in
      nodejs-lts) version=24.23.0 ;;
      libicu) version=79.1 ;;
      npm) version=12.2.3 ;;
      krb5) version=1.22.3 ;;
      rust-std-aarch64-linux-android) version=1.100.1 ;;
      getconf) version=0.6-1 ;;
      *) exit 2 ;;
    esac
    printf '%s | %s | mock/stable\n' "$2" "$version"
    ;;
  *) exit 2 ;;
esac
MOCK
cat > "$MOCK_BIN/dpkg" <<'MOCK'
#!/usr/bin/env bash
[[ "$1" == --print-architecture ]] && { printf 'aarch64\n'; exit 0; }
exit 2
MOCK
cat > "$MOCK_BIN/dpkg-query" <<'MOCK'
#!/usr/bin/env bash
package="${@: -1}"
case "$package" in
  nodejs-lts) version=24.22.3 ;;
  libicu) version=79.1 ;;
  npm) version=12.2.3 ;;
  krb5) version=1.22.3 ;;
  rust-std-aarch64-linux-android) version=1.100.1 ;;
  getconf) version=0.6-1 ;;
  clang) version=21.1.8-3 ;;
  *) exit 2 ;;
esac
printf '%s\n' "$version"
MOCK
cat > "$MOCK_BIN/curl" <<'MOCK'
#!/usr/bin/env bash
set -Eeuo pipefail
output=''
url=''
while (($#)); do
  case "$1" in
    --output) output="$2"; shift 2 ;;
    https://*) url="$1"; shift ;;
    *) shift ;;
  esac
done
[[ -n "$output" && -n "$url" ]]
printf '%s\n' "$url" >> "$MOCK_CURL_LOG"
cp "$MOCK_NODE_DEB_SOURCE" "$output"
MOCK
cat > "$MOCK_BIN/dpkg-deb" <<'MOCK'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ "$1" == -f && -f "$2" ]]
case "$3" in
  Package) printf 'nodejs-lts\n' ;;
  Version) printf '%s\n' "${MOCK_NODE_DEB_VERSION:-24.22.3}" ;;
  Architecture) printf '%s\n' "${MOCK_NODE_DEB_ARCH:-aarch64}" ;;
  *) exit 2 ;;
esac
MOCK
cat > "$MOCK_BIN/npm" <<'MOCK'
#!/usr/bin/env bash
printf '12.2.3\n'
MOCK
cat > "$MOCK_BIN/rustc" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
  --version) printf 'rustc 1.100.1 (mock)\n' ;;
  --print) printf '%s\n' "$MOCK_RUST_LIBDIR" ;;
  *) exit 2 ;;
esac
MOCK
cat > "$MOCK_BIN/cargo" <<'MOCK'
#!/usr/bin/env bash
printf 'cargo 1.100.1 (mock)\n'
MOCK
cat > "$MOCK_BIN/clang" <<'MOCK'
#!/usr/bin/env bash
printf 'clang version 21.1.8\n'
MOCK
cat > "$MOCK_BIN/clang++" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
cat > "$MOCK_BIN/python3" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then printf 'Python 3.14.10\n'; exit 0; fi
exec "$REAL_PYTHON3" "$@"
MOCK
cat > "$MOCK_BIN/cmake" <<'MOCK'
#!/usr/bin/env bash
printf 'cmake version 4.5.1\n'
MOCK
cat > "$MOCK_BIN/make" <<'MOCK'
#!/usr/bin/env bash
printf 'GNU Make 4.4.1\n'
MOCK
cat > "$MOCK_BIN/readelf" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
chmod +x "$MOCK_BIN"/*
export MOCK_APT_LOG="$TMP/apt.log" MOCK_CURL_LOG="$TMP/curl.log" \
  MOCK_NODE_DEB_SOURCE="$TMP/nodejs-lts_24.22.3_aarch64.deb" \
  MOCK_RUST_LIBDIR REAL_PYTHON3
export TMPDIR="$TMP/toolchain-tmp"
PATH="$MOCK_BIN:$MOCK_PREFIX/bin:/usr/bin:/bin"
export PATH
[[ "$(vscode_bionic_runtime_source_get_string "$MOCK_ROOT/runtime/manifest/runtime.json" package_version)" == 24.22.3 ]] || fail 'runtime source package version was not read exactly'
[[ "$(vscode_bionic_runtime_source_get_string "$MOCK_ROOT/runtime/manifest/runtime.json" package_sha256)" == "$MOCK_NODE_DEB_SHA" ]] || fail 'runtime source package SHA-256 was not read exactly'
expected_node_deb="$TMPDIR/vscode-bionic-node-package/nodejs-lts_24.22.3_aarch64.deb"
prepared_node_deb="$(vscode_bionic_prepare_pinned_node_deb \
  "$MOCK_ROOT" 24.22.3 "$TMPDIR/vscode-bionic-node-package")" || fail 'pinned Node package preparation failed'
[[ "$prepared_node_deb" == "$expected_node_deb" ]] || fail 'pinned Node package preparation stdout contains non-path output'
vscode_bionic_bootstrap_termux_toolchain "$MOCK_ROOT" "$MOCK_PREFIX" \
  "$MOCK_ROOT/ci/toolchain.lock.json" 'getconf=0.6-1' >/dev/null || fail 'shared bootstrap failed against mocked Bionic toolchain'
grep -Fxq 'ARG:install' "$MOCK_APT_LOG" && grep -Fxq 'ARG:curl' "$MOCK_APT_LOG" || fail 'shared bootstrap did not bootstrap curl before the Node package fetch'
grep -Fxq 'ARG:--allow-downgrades' "$MOCK_APT_LOG" || fail 'shared bootstrap does not allow the immutable historical Node package to be installed'
grep -Fxq "ARG:$expected_node_deb" "$MOCK_APT_LOG" || fail 'shared bootstrap did not pass the exact local Node .deb path as an APT argument'
if grep -Fxq 'ARG:nodejs-lts=24.22.3' "$MOCK_APT_LOG"; then fail 'shared bootstrap still requests removed Node 24.22.3 from the rolling APT index'; fi
grep -Fq 'https://termux.librehat.com/apt/termux-main/pool/main/n/nodejs-lts/nodejs-lts_24.22.3_aarch64.deb' "$MOCK_CURL_LOG" || fail 'shared bootstrap did not use the verified Node package mirror'
grep -Fxq 'ARG:rust-std-aarch64-linux-android=1.100.1' "$MOCK_APT_LOG" || fail 'shared bootstrap did not install the pinned Rust Android std package'
grep -Fxq 'ARG:getconf=0.6-1' "$MOCK_APT_LOG" || fail 'assembly-specific getconf pin was not forwarded to the common install transaction'

# A package with the wrong digest or metadata must be rejected before APT
# installs it, even when the mirror responds successfully.
MOCK_BAD_ROOT="$TMP/bad-source"
mkdir -p "$MOCK_BAD_ROOT/runtime/manifest"
cp "$MOCK_ROOT/runtime/manifest/runtime.json" "$MOCK_BAD_ROOT/runtime/manifest/runtime.json"
python3 - "$MOCK_BAD_ROOT/runtime/manifest/runtime.json" <<'PY'
import json,pathlib,sys
p=pathlib.Path(sys.argv[1]); d=json.loads(p.read_text())
d['runtime']['source']['package_sha256']='0'*64
p.write_text(json.dumps(d,indent=2)+'\n')
PY
if vscode_bionic_prepare_pinned_node_deb "$MOCK_BAD_ROOT" 24.22.3 "$TMP/bad-node-deb" >/dev/null 2>&1; then
  fail 'shared Node package bootstrap accepted a mismatching package SHA-256'
fi
if MOCK_NODE_DEB_VERSION=24.23.0 vscode_bionic_prepare_pinned_node_deb \
  "$MOCK_ROOT" 24.22.3 "$TMP/bad-node-version" >/dev/null 2>&1; then
  fail 'shared Node package bootstrap accepted a mismatching .deb Version field'
fi
if MOCK_NODE_DEB_ARCH=arm vscode_bionic_prepare_pinned_node_deb \
  "$MOCK_ROOT" 24.22.3 "$TMP/bad-node-architecture" >/dev/null 2>&1; then
  fail 'shared Node package bootstrap accepted a mismatching .deb Architecture field'
fi

# Both build paths delegate all common bootstrap/version checks to this one implementation.
grep -Fq 'source "$ROOT/ci/termux-toolchain-bootstrap.sh"' "$ASSEMBLY" || fail 'assembly does not source the shared helper'
grep -Fq 'source "$ROOT/ci/termux-toolchain-bootstrap.sh"' "$BUILDER" || fail 'standalone builder does not source the shared helper'
grep -Fq 'vscode_bionic_bootstrap_termux_toolchain "$ROOT" "$TERMUX_SYSTEM_PREFIX" "$TOOLCHAIN_LOCK" "getconf=$GETCONF_VERSION"' "$ASSEMBLY" || fail 'assembly does not pass its getconf-only package pin to the shared helper'
grep -Fq 'vscode_bionic_bootstrap_termux_toolchain "$ROOT" "$PREFIX" "$LOCK"' "$BUILDER" || fail 'standalone builder does not use the same common bootstrap'

for script in "$ASSEMBLY" "$BUILDER"; do
  if grep -Eq '^(termux_candidate_version|termux_published_versions|require_termux_published|tool_banner_version)\(\)' "$script"; then
    fail "duplicate repository or tool-banner implementation remains in $script"
  fi
  if grep -Eq 'apt-get (update|install)|apt-cache (policy|madison)' "$script"; then
    fail "APT bootstrap implementation remains in $script"
  fi
done

grep -Fq 'rustc --print target-libdir --target aarch64-linux-android' "$BOOTSTRAP" || fail 'shared bootstrap does not verify Rust Android target libraries'
grep -Fq 'runtime/manifest/runtime.json' "$BOOTSTRAP" || fail 'shared bootstrap does not verify Node binary SHA-256'
grep -Fq 'getconf LONG_BIT' "$ASSEMBLY" || fail 'assembly-specific getconf ABI check was lost'
if grep -Fq 'getconf' "$BUILDER"; then fail 'standalone addon builder unexpectedly acquired assembly-only getconf dependency'; fi

printf '%s\n' 'PASS: assembly and standalone addon builder share one pinned Termux/Bionic bootstrap; getconf remains assembly-specific'
