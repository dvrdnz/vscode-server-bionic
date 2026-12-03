#!/data/data/com.termux/files/usr/bin/bash
set -Eeuo pipefail

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "$ROOT/ci/source-provenance.sh"
source "$ROOT/ci/addon-library-policy.sh"
SOURCE_COMMIT="$(vscode_bionic_resolve_source_commit "$ROOT")" || fail 'cannot establish clean source provenance'
# A CI build supplies the verified source identity together with the commit
# timestamp. If the identity arrives but the timestamp does not, a build input
# was lost on the way into the container. Falling back to the constant default
# would silently produce a package that is not reproducible from its commit.
if [[ -n "${BIONIC_SOURCE_COMMIT:-}" && -z "${SOURCE_DATE_EPOCH:-}" ]]; then
  fail 'SOURCE_DATE_EPOCH must be supplied together with the verified source commit'
fi
TERMUX_SYSTEM_PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
TMPDIR="${TMPDIR:-$TERMUX_SYSTEM_PREFIX/tmp}"
export TMPDIR
WORK="${WORK_DIR:-$TMPDIR/vscode-bionic-build}"
STAGE="${STAGE_ROOT:-$WORK/stage}"
OUT="${OUT_DIR:-${WORK%/*}/vscode-bionic-out}"
TOOLCHAIN_LOCK="$ROOT/ci/toolchain.lock.json"
ADDON_HASH_MODE="${ADDON_HASH_MODE:-auto}"
[[ "$ADDON_HASH_MODE" == auto || "$ADDON_HASH_MODE" == bootstrap || "$ADDON_HASH_MODE" == release ]] || { printf "ERROR: ADDON_HASH_MODE must be auto, bootstrap or release\\n" >&2; exit 1; }
HOME="${HOME:-${TERMUX_SYSTEM_PREFIX%/usr}/home}"
export HOME


log() { printf '\n==== %s ====\n' "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || fail "required command missing: $1"; }
get_toolchain() {
  python3 - "$TOOLCHAIN_LOCK" "$@" <<'PY'
import json,sys
value=json.load(open(sys.argv[1]))
for key in sys.argv[2:]: value=value[key]
print("" if value is None else value)
PY
}


termux_candidate_version() {
  local package="$1" candidate
  candidate="$(apt-cache policy "$package" 2>/dev/null | sed -n 's/^[[:space:]]*Candidate: //p' | head -n1)"
  printf '%s' "$candidate"
}

termux_published_versions() {
  # apt-cache madison prints "<package> | <version> | <origin>", but it pads the
  # package name and the version to a fixed width and right-aligns both fields.
  # A short package name therefore produces leading whitespace and shifts every
  # field, so the version is not at a fixed position. Split on the pipe and
  # trim the field instead of counting fields.
  apt-cache madison "$1" 2>/dev/null | awk -F'|' '{ version=$2; gsub(/[[:space:]]/, "", version); if (version != "") print version }'
}

require_termux_published() {
  local package="$1" version="$2" available candidate published
  candidate="$(termux_candidate_version "$package")"
  # The pinned version has to stay published in the pinned repository, but it
  # does not have to be the repository candidate. The toolchain lock pins the
  # exact versions the device evidence was collected with, and the packaged
  # runtime carries its own pinned Node binary instead of the one a device
  # would install from the repository, so a newer candidate leaves the pin and
  # the verified payload untouched. A version that the repository no longer
  # publishes fails closed here, with the published versions named, instead of
  # failing inside the package manager halfway through the build.
  available="$(termux_published_versions "$package" | grep -Fx "$version" || true)"
  if [[ -z "$available" ]]; then
    published="$(termux_published_versions "$package" | tr '\n' ' ')"
    fail "pinned Termux package $package=$version is not published in the pinned repository (candidate: ${candidate:-none}; published: ${published:-none}); update the pin in ci/toolchain.lock.json"
  fi
}

tool_banner_version() {
  # Extracts the version from a "<tool> version <x.y.z>" banner. A banner
  # can carry the build identity in front of the version, for example
  # "Android (13989888, +pgo, ...) clang version 21.0.0 (...)", so the version
  # is not at a fixed field position and must not be read by field index.
  # awk exits after the first match instead of piping into head: a pipe that
  # closes early would raise SIGPIPE, which fails the build under pipefail.
  awk '{ if (match($0, /version [0-9][0-9.]*/)) { print substr($0, RSTART + 8, RLENGTH - 8); exit } }'
}

need realpath
need sha256sum
source "$ROOT/ci/build-path-guards.sh"
source "$ROOT/ci/toolchain-lock.sh"
vscode_bionic_verify_toolchain_lock "$TOOLCHAIN_LOCK"
TERMUX_IMAGE_REF="$(vscode_bionic_get_termux_image_ref "$TOOLCHAIN_LOCK")"
RUST_STD_ANDROID_VERSION="$(vscode_bionic_get_rust_std_version "$TOOLCHAIN_LOCK")"
GETCONF_VERSION="$(vscode_bionic_lock_get_string "$TOOLCHAIN_LOCK" termux_packages getconf)"
[[ "$GETCONF_VERSION" =~ ^[0-9]+\.[0-9]+-[0-9]+$ ]] || fail "invalid pinned getconf package version: $GETCONF_VERSION"
vscode_bionic_require_termux_container "$TERMUX_IMAGE_REF"
vscode_bionic_guard_paths "$ROOT" "$TERMUX_SYSTEM_PREFIX" "$TMPDIR" "$WORK" "$STAGE" "$OUT"
mkdir -p "$TMPDIR"
need apt-get
need apt-cache
log 'Install Termux build dependencies'
# The Termux package wrapper replaces the apt source with a randomly chosen
# mirror before it updates the index and again before it installs, and mirrors
# can lag behind the canonical repository by days. The pinned package versions
# are verified against that index, so the build pins the repository itself and
# never lets the wrapper choose it.
TERMUX_REPOSITORY="$(vscode_bionic_get_termux_repository "$TOOLCHAIN_LOCK")"
read -r TERMUX_REPOSITORY_URL TERMUX_REPOSITORY_SUITE TERMUX_REPOSITORY_COMPONENT <<< "$TERMUX_REPOSITORY"
TERMUX_SOURCES_DIR="$TERMUX_SYSTEM_PREFIX/etc/apt"
TERMUX_SOURCES_LIST="$TERMUX_SOURCES_DIR/sources.list"
mkdir -p "$TERMUX_SOURCES_DIR/sources.list.d"
printf 'deb %s %s %s\n' \
  "$TERMUX_REPOSITORY_URL" "$TERMUX_REPOSITORY_SUITE" "$TERMUX_REPOSITORY_COMPONENT" > "$TERMUX_SOURCES_LIST"
rm -f "$TERMUX_SOURCES_DIR/sources.list.d/"*.list
apt-get update

log 'Verify that every pinned Termux package version is still published'
# The bootstrap has no Python yet, so the pins are read with the Bash-only
# lock reader. A pin that the repository no longer publishes fails here with
# the published versions named, instead of an opaque package-manager error
# during installation. The pin does not have to be the repository candidate:
# the toolchain lock pins the exact versions the device evidence was collected
# with, and the packaged runtime carries its own pinned Node binary.
preflight_node="$(vscode_bionic_lock_get_string "$TOOLCHAIN_LOCK" termux_packages nodejs-lts)"
preflight_icu="$(vscode_bionic_lock_get_string "$TOOLCHAIN_LOCK" termux_packages libicu)"
preflight_npm="$(vscode_bionic_lock_get_string "$TOOLCHAIN_LOCK" termux_packages npm)"
preflight_krb5="$(vscode_bionic_lock_get_string "$TOOLCHAIN_LOCK" termux_packages krb5)"
require_termux_published nodejs-lts "$preflight_node"
require_termux_published libicu "$preflight_icu"
require_termux_published npm "$preflight_npm"
require_termux_published krb5 "$preflight_krb5"
require_termux_published rust-std-aarch64-linux-android "$RUST_STD_ANDROID_VERSION"
require_termux_published getconf "$GETCONF_VERSION"
# Every pinned Termux package is requested at its pinned version. Without
# the version constraint apt installs the repository candidate, which drifts
# away from the toolchain lock and fails the version check below.
apt-get install -y "nodejs-lts=$preflight_node" "libicu=$preflight_icu" "npm=$preflight_npm" clang rust "rust-std-aarch64-linux-android=$RUST_STD_ANDROID_VERSION" python cmake make binutils git curl tar gzip dpkg openssl openssl-tool pkg-config xz-utils coreutils findutils grep sed gawk "krb5=$preflight_krb5" "getconf=$GETCONF_VERSION" libc++
need python3
SERVER_COMMIT="$(python3 - "$ROOT/runtime/manifest/patches.json" <<'PY'
import json,sys
patches=json.load(open(sys.argv[1]))['patches']
commits={p['target_commit'] for p in patches}
if len(commits)!=1: raise SystemExit('patch manifest must pin exactly one VS Code commit')
print(next(iter(commits)))
PY
)"
SERVER_VERSION="$(python3 - "$ROOT/runtime/manifest/patches.json" <<'PY'
import json,sys
versions={p['target_version'] for p in json.load(open(sys.argv[1]))['patches']}
if len(versions)!=1: raise SystemExit('patch manifest must pin exactly one VS Code version')
print(next(iter(versions)))
PY
)"
SERVER_URL="https://update.code.visualstudio.com/commit:${SERVER_COMMIT}/server-linux-arm64/stable"
SERVER_ARCHIVE_SHA_EXPECTED="$(get_toolchain server_archive sha256)"
NODE_VERSION="$(get_toolchain termux_packages nodejs-lts)"
ICU_VERSION="$(get_toolchain termux_packages libicu)"
NPM_BOOTSTRAP_VERSION="$(get_toolchain termux_packages npm)"
KRB5_VERSION="$(get_toolchain termux_packages krb5)"
CLANG_VERSION="$(get_toolchain build_tools clang)"
CLANG_BANNER_VERSION="$(get_toolchain build_tools clang_banner_version)"
RUST_VERSION="$(get_toolchain build_tools rustc)"
PYTHON_VERSION="$(get_toolchain build_tools python)"
CMAKE_VERSION="$(get_toolchain build_tools cmake)"
MAKE_VERSION="$(get_toolchain build_tools make)"
NPM_CLI_COMMIT="$(get_toolchain npm_cli commit)"
NPM_CLI_VERSION="$(get_toolchain npm_cli version)"
NODE_GYP_VERSION="$(get_toolchain npm_cli node_gyp_version)"

for c in curl sha256sum dpkg-deb git python3 tar openssl node npm cargo rustc clang clang++ make cmake readelf dpkg-query od awk base64; do need "$c"; done
[[ "$(dpkg --print-architecture)" == aarch64 ]] || fail "Termux build container architecture must be aarch64"

log 'Validate source manifests'
python3 "$ROOT/tools/validate_manifests.py"
if [[ "$ADDON_HASH_MODE" == auto ]]; then
  ADDON_HASH_MODE="$(python3 - "$ROOT/runtime/manifest/addons.json" <<'PY'
import json,sys
addons=json.load(open(sys.argv[1]))["addons"]
pending=[a.get("sha256") is None for a in addons]
if not addons:
    raise SystemExit("addon manifest is empty")
if all(pending):
    print("bootstrap")
elif not any(pending):
    print("release")
else:
    raise SystemExit("mixed addon hash state: either all outputs must be pending for bootstrap or all pinned for release")
PY
  )" || fail "cannot resolve addon hash mode"
fi
printf "ADDON_HASH_MODE=%s\n" "$ADDON_HASH_MODE"

log 'Check pinned Termux toolchain'
[[ "$(node --version)" == "v$NODE_VERSION" ]] || fail "Node must be v$NODE_VERSION, got $(node --version)"
[[ "$(npm --version)" == "$NPM_BOOTSTRAP_VERSION" ]] || fail "npm bootstrap must be $NPM_BOOTSTRAP_VERSION, got $(npm --version)"
[[ "$(dpkg-query -W -f='${Version}' nodejs-lts)" == "$NODE_VERSION" ]] || fail 'nodejs-lts package version mismatch'
[[ "$(dpkg-query -W -f='${Version}' libicu)" == "$ICU_VERSION" ]] || fail 'libicu package version mismatch'
[[ "$(dpkg-query -W -f='${Version}' krb5)" == "$KRB5_VERSION" ]] || fail 'krb5 package version mismatch'
[[ "$(dpkg-query -W -f='${Version}' getconf)" == "$GETCONF_VERSION" ]] || fail 'getconf package version mismatch'
[[ "$(getconf LONG_BIT)" == 64 ]] || fail 'getconf LONG_BIT must report 64 for the AArch64 target'
[[ "$(rustc --version | awk '{print $2}')" == "$RUST_VERSION" ]] || fail "rustc must be $RUST_VERSION"
[[ "$(cargo --version | awk '{print $2}')" == "$RUST_VERSION" ]] || fail "cargo must be $RUST_VERSION"
[[ "$(dpkg-query -W -f='${Version}' rust-std-aarch64-linux-android)" == "$RUST_STD_ANDROID_VERSION" ]] || fail "rust-std-aarch64-linux-android must be $RUST_STD_ANDROID_VERSION"
RUST_ANDROID_LIBDIR="$(rustc --print target-libdir --target aarch64-linux-android)"
for crate in std core alloc; do
  compgen -G "$RUST_ANDROID_LIBDIR/lib$crate-*.rlib" >/dev/null || fail "Rust Android target library missing: lib$crate"
done
installed_clang="$(dpkg-query -W -f='${Version}' clang)"
[[ "${installed_clang%%-*}" == "$CLANG_VERSION" ]] || fail "clang package must be $CLANG_VERSION, got $installed_clang"
clang_banner="$(clang --version | head -n1)"
clang_banner_version="$(printf '%s\n' "$clang_banner" | tool_banner_version)"
[[ -n "$clang_banner_version" ]] || fail "cannot read the clang version from the banner: $clang_banner"
[[ "$clang_banner_version" == "$CLANG_BANNER_VERSION" ]] || fail "clang banner must report $CLANG_BANNER_VERSION, got $clang_banner_version: $clang_banner"
[[ "$(python3 --version | awk '{print $2}')" == "$PYTHON_VERSION" ]] || fail "Python must be $PYTHON_VERSION"
[[ "$(cmake --version | awk 'NR==1 {print $3}')" == "$CMAKE_VERSION" ]] || fail "CMake must be $CMAKE_VERSION"
[[ "$(make --version | awk 'NR==1 {print $3}')" == "$MAKE_VERSION" ]] || fail "GNU Make must be $MAKE_VERSION"

mkdir -p "$OUT"
if find "$OUT" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
  fail "OUT_DIR must be empty before a build to prevent stale package reuse: $OUT"
fi
rm -rf "$WORK" "$STAGE"
mkdir -p "$WORK/downloads" "$WORK/toolchain" "$WORK/sources" \
  "$STAGE/lib/vscode-server-bionic/runtime/bin" \
  "$STAGE/lib/vscode-server-bionic/runtime/lib" \
  "$STAGE/lib/vscode-server-bionic/server"
PAYLOAD="$STAGE/lib/vscode-server-bionic"

log 'Download and verify exact Node and ICU .deb inputs'
python3 - "$ROOT/runtime/manifest/runtime.json" > "$WORK/runtime-packages.tsv" <<'PY'
import json,sys
m=json.load(open(sys.argv[1]))
r=m['runtime']['source']
print('\t'.join(['nodejs-lts',r['repository'],r['package_file'],r['package_version'],r['package_architecture'],r['package_sha256']]))
for d in m['runtime_package_inputs']:
    print('\t'.join([d['package'],d['repository'],d['package_file'],d['version'],d['architecture'],d['package_sha256']]))
PY
while IFS=$'\t' read -r package repository rel version architecture expected; do
  file="$WORK/downloads/${package}.deb"
  curl --fail --location --retry 3 --retry-all-errors "$repository/$rel" --output "$file"
  actual="$(sha256sum "$file" | awk '{print $1}')"
  [[ "$actual" == "$expected" ]] || fail "$package package hash mismatch: expected $expected got $actual"
  actual_name="$(dpkg-deb -f "$file" Package)"
  actual_version="$(dpkg-deb -f "$file" Version)"
  actual_arch="$(dpkg-deb -f "$file" Architecture)"
  [[ "$actual_name" == "$package" && "$actual_version" == "$version" && "$actual_arch" == "$architecture" ]] || fail "$package .deb metadata mismatch: $actual_name $actual_version $actual_arch"
  dpkg-deb --extract "$file" "$WORK/toolchain"
done < "$WORK/runtime-packages.tsv"

TERMUX_PREFIX="$TERMUX_SYSTEM_PREFIX"
NODE="$TERMUX_PREFIX/bin/node"
[[ -x "$NODE" ]] || fail 'Termux nodejs-lts package did not install node'
[[ -f "$TERMUX_PREFIX/include/node/config.gypi" ]] || fail 'Node headers/config.gypi missing'
export PATH="$TERMUX_PREFIX/bin:$PATH"
export LD_LIBRARY_PATH="$TERMUX_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
EXPECTED_NODE_SHA="$(python3 - "$ROOT/runtime/manifest/runtime.json" <<'PY'
import json,sys
print(json.load(open(sys.argv[1]))['runtime']['sha256'])
PY
)"
ACTUAL_NODE_SHA="$(sha256sum "$NODE" | awk '{print $1}')"
[[ "$ACTUAL_NODE_SHA" == "$EXPECTED_NODE_SHA" ]] || fail "installed Node binary hash mismatch: expected $EXPECTED_NODE_SHA got $ACTUAL_NODE_SHA"

log 'Configure deterministic build environment'
export TZ=UTC LC_ALL=C.UTF-8 LANG=C.UTF-8 ZERO_AR_DATE=1
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1795910400}"
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]] || fail "SOURCE_DATE_EPOCH must be a non-negative Unix timestamp: $SOURCE_DATE_EPOCH"
export CC=clang CXX=clang++ npm_config_arch=arm64
export npm_config_nodedir="$TERMUX_PREFIX"
export NODE_OPTIONS="--require=$ROOT/runtime/platform-linux-quiet.cjs"
export npm_config_python="$(command -v python3)"
export npm_config_build_from_source=true
export CARGO_HOME="$WORK/cargo-home"
export CARGO_TARGET_DIR="$WORK/cargo-target"
mkdir -p "$CARGO_HOME" "$CARGO_TARGET_DIR"

log 'Fetch npm CLI v11.20.0 with its locked node-gyp 12.4.0'
NPM_CLI="$WORK/npm-cli"
NPM_CLI_REPOSITORY="$(get_toolchain npm_cli repository)"
git clone --quiet --filter=blob:none --no-checkout "$NPM_CLI_REPOSITORY" "$NPM_CLI"
git -C "$NPM_CLI" fetch --quiet --depth 1 origin "$NPM_CLI_COMMIT"
git -C "$NPM_CLI" checkout --quiet --detach FETCH_HEAD
[[ "$(git -C "$NPM_CLI" rev-parse HEAD)" == "$NPM_CLI_COMMIT" ]] || fail 'npm CLI source commit mismatch'
(cd "$NPM_CLI" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund)
NPM_TAR_VERSION="$(node -p "require('$NPM_CLI/package-lock.json').packages['node_modules/tar'].version")"
[[ -f "$NPM_CLI/node_modules/tar/package.json" && "$(node -p "require('$NPM_CLI/node_modules/tar/package.json').version")" == "$NPM_TAR_VERSION" ]] || fail 'pinned npm CLI tar dependency is missing or mismatched'
NPM11="$NPM_CLI/bin/npm-cli.js"
NODE_GYP="$NPM_CLI/node_modules/node-gyp/bin/node-gyp.js"
[[ "$(node "$NPM11" --version)" == "$NPM_CLI_VERSION" ]] || fail "pinned npm CLI must be $NPM_CLI_VERSION"
[[ "$(node "$NODE_GYP" --version)" == "v$NODE_GYP_VERSION" ]] || fail "pinned node-gyp must be $NODE_GYP_VERSION"

log 'Download and verify official VS Code Server archive'
curl --fail --location --retry 3 --retry-all-errors "$SERVER_URL" --output "$WORK/downloads/vscode-server-linux-arm64.tar.gz"
SERVER_ARCHIVE_SHA_ACTUAL="$(sha256sum "$WORK/downloads/vscode-server-linux-arm64.tar.gz" | awk '{print $1}')"
if [[ -n "$SERVER_ARCHIVE_SHA_EXPECTED" && "$SERVER_ARCHIVE_SHA_ACTUAL" != "$SERVER_ARCHIVE_SHA_EXPECTED" ]]; then
  fail "official VS Code Server archive SHA-256 mismatch: expected $SERVER_ARCHIVE_SHA_EXPECTED got $SERVER_ARCHIVE_SHA_ACTUAL"
fi
python3 "$ROOT/ci/extract-server.py" "$WORK/downloads/vscode-server-linux-arm64.tar.gz" "$WORK/server-extracted"
python3 - "$WORK/server-extracted" "$PAYLOAD/server" "$SERVER_COMMIT" "$SERVER_VERSION" <<'PY'
import json,pathlib,shutil,sys
source=pathlib.Path(sys.argv[1]); dest=pathlib.Path(sys.argv[2]); commit=sys.argv[3]; version=sys.argv[4]
products=list(source.rglob('product.json'))
matching=[]
for candidate in products:
    product=json.loads(candidate.read_text())
    if product.get('commit') == commit and product.get('version') == version:
        matching.append(candidate)
if len(matching)!=1: raise SystemExit(f'expected exactly one product.json for {version}/{commit}, found {len(matching)}')
server=matching[0].parent
if dest.exists(): shutil.rmtree(dest)
shutil.copytree(server,dest,symlinks=True)
print(f'SERVER_ARCHIVE_OK version={version} commit={commit}')
PY


log 'Apply exact-byte VS Code patches'
PATCH_STAGING="$WORK/patched-server-files"
python3 "$ROOT/tools/apply_patches.py" \
  --server-root "$PAYLOAD/server" \
  --manifest "$ROOT/runtime/manifest/patches.json" \
  --patch-dir "$ROOT/dependencies/patches" \
  --repo-root "$ROOT" \
  --staging-dir "$PATCH_STAGING"
cp -a "$PATCH_STAGING/." "$PAYLOAD/server/"
log 'Exclude GitHub Copilot from the Bionic Model 3 server profile'
python3 "$ROOT/ci/bionic-extension-exclusions.py" \
  "$PAYLOAD/server" \
  --manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" \
  --apply
log 'Verify Bionic extension exclusions'
python3 "$ROOT/ci/bionic-extension-exclusions.py" \
  "$PAYLOAD/server" \
  --manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" \
  --verify
log 'Enforce the upstream native ELF artifact policy'
python3 "$ROOT/ci/native-artifact-policy.py" \
  "$PAYLOAD/server" \
  --policy "$ROOT/runtime/manifest/native-artifacts.json" \
  --exclusions-manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" \
  --apply --bootstrap
log 'Build the upstream native addons'
python3 - "$ROOT" <<'PY' > "$WORK/addons.tsv"
import json,pathlib,sys
root=pathlib.Path(sys.argv[1])
lock=json.loads((root/'dependencies/upstream.lock.json').read_text())
locked={x['name']:x for x in lock['dependencies']}
addons=json.loads((root/'runtime/manifest/addons.json').read_text())['addons']
for a in addons:
    if a['source_type']=='project': continue
    x=locked[a['source_ref']]
    if x['source_type']=='git':
        fields=[a['name'],a['source_ref'],a['artifact'],a['version'],'git',x['repository'],x['commit'],'','']
    else:
        fields=[a['name'],a['source_ref'],a['artifact'],a['version'],'npm','', '',x['tarball'],x['integrity']]
    print('|'.join(fields))
PY
while IFS='|' read -r name ref artifact version source_type repository commit tarball integrity; do
  source="$WORK/sources/$ref"
  if [[ "$source_type" == "git" ]]; then
    git clone --quiet --filter=blob:none --no-checkout "$repository" "$source"
    git -C "$source" fetch --quiet --depth 1 origin "$commit"
    git -C "$source" checkout --quiet --detach FETCH_HEAD
    [[ "$(git -C "$source" rev-parse HEAD)" == "$commit" ]] || fail "$name source commit mismatch"
    if [[ -f "$source/.gitmodules" ]]; then
      log "Initialize pinned submodules for $name"
      git -C "$source" submodule sync --recursive
      git -C "$source" submodule update --init --recursive
      if git -C "$source" submodule status --recursive | grep -E "^[+-U]"; then
        fail "$name has an uninitialized, mismatched or conflicted submodule"
      fi
      git -C "$source" submodule status --recursive > "$WORK/sources/${ref}.submodules.txt"
    fi
  else
    [[ -n "$tarball" && -n "$integrity" ]] ||
      fail "$name: npm tarball/integrity missing after lock parsing"
    archive="$WORK/downloads/${name//\//_}.tgz"
    curl --fail --location --retry 3 --retry-all-errors "$tarball" --output "$archive"
    actual_integrity="sha512-$(openssl dgst -sha512 -binary "$archive" | base64 -w0)"
    [[ "$actual_integrity" == "$integrity" ]] || fail "$name npm SRI mismatch"
    mkdir -p "$source"
    tar -xzf "$archive" --strip-components=1 -C "$source"
  fi

  python3 - "$source/package.json" "$name" "$version" <<'PY'
import json,sys
p=json.load(open(sys.argv[1]))
if p.get('name') != sys.argv[2] or p.get('version') != sys.argv[3]:
    raise SystemExit(f"source package identity mismatch: expected {sys.argv[2]}@{sys.argv[3]}, got {p.get('name')}@{p.get('version')}")
PY

  target_package="$PAYLOAD/server/node_modules/$name"
  [[ -f "$target_package/package.json" ]] || fail "$name is absent from the pinned VS Code Server archive"
  python3 - "$target_package/package.json" "$name" "$version" <<'PY'
import json,sys
p=json.load(open(sys.argv[1]))
if p.get('name') != sys.argv[2] or p.get('version') != sys.argv[3]:
    raise SystemExit(f"server addon identity mismatch: expected {sys.argv[2]}@{sys.argv[3]}, got {p.get('name')}@{p.get('version')}")
PY

  # Runtime JS dependencies already come from the exact official server archive.
  # Only the header-only N-API build dependency is installed in source workspace.
  if [[ "$name" != "@vscode/native-watchdog" ]]; then
    api_version="$(get_toolchain node_addon_api "$name" version)"
    api_spec="$(get_toolchain node_addon_api "$name" package_spec)"
    api_tarball="$(get_toolchain node_addon_api "$name" tarball)"
    api_integrity="$(get_toolchain node_addon_api "$name" integrity)"
    declared="$(python3 - "$source/package.json" <<'PY'
import json,sys
p=json.load(open(sys.argv[1]))
print(p.get('dependencies',{}).get('node-addon-api',p.get('devDependencies',{}).get('node-addon-api','')))
PY
)"
    [[ "$declared" == "$api_spec" ]] || fail "$name node-addon-api dependency changed: expected $api_spec got $declared"
    api_archive="$WORK/downloads/node-addon-api-${api_version}.tgz"
    if [[ ! -f "$api_archive" ]]; then
      curl --fail --location --retry 3 --retry-all-errors "$api_tarball" --output "$api_archive"
      actual_api_integrity="sha512-$(openssl dgst -sha512 -binary "$api_archive" | base64 -w0)"
      [[ "$actual_api_integrity" == "$api_integrity" ]] || fail "node-addon-api $api_version SRI mismatch"
    fi
    api_dir="$source/node_modules/node-addon-api"
    mkdir -p "$api_dir"
    tar -xzf "$api_archive" --strip-components=1 -C "$api_dir"
    [[ "$(node -p "require('$api_dir/package.json').version")" == "$api_version" ]] || fail "$name node-addon-api version mismatch"
  fi

  # The pinned Termux node headers set the gyp variable OS=android, and
  # node-gyp copies those variables into the generated build configuration. An
  # addon whose build file only selects its Unix implementation for OS=mac or
  # OS=linux would compile without its platform sources, so the declared
  # source patch is applied to the verified upstream tree before the build.
  python3 "$ROOT/ci/apply-addon-source-patch.py" \
    --manifest "$ROOT/runtime/manifest/addons.json" \
    --addon "$name" \
    --source-dir "$source" ||
    fail "$name source patch failed"

  [[ -f "$source/binding.gyp" ]] || fail "$name source has no binding.gyp"
  gyp_args=(--nodedir="$TERMUX_PREFIX" --arch=arm64 --release)
  case "$name" in
    "@vscode/sqlite3")
      (cd "$source" && NODE_PATH="$NPM_CLI/node_modules" node "$NODE_GYP" rebuild "${gyp_args[@]}")
      ;;
    "kerberos")
      # Link mode, not runtime-loading mode. In runtime-loading mode the addon
      # hardcodes the library names "libgssapi_krb5.so.2", "libkrb5.so.3" and
      # "libcom_err.so.2" and dlopens them at load time. Termux ships MIT krb5
      # 1.22.3 with libcom_err.so.3, so that name does not exist there and the
      # addon would fail to load. Link mode lets the linker record the SONAMEs
      # of the libraries actually used, which keeps the addon loadable on
      # Bionic and leaves the transitive com_err dependency to the loader.
      (cd "$source" && node "$NODE_GYP" rebuild "${gyp_args[@]}" --kerberos_use_rtld=false)
      ;;
    *)
      (cd "$source" && node "$NODE_GYP" rebuild "${gyp_args[@]}")
      ;;
  esac
  filename="${artifact##*/}"
  built="$source/build/Release/$filename"
  [[ -f "$built" ]] || fail "$name did not produce $built"
  target="$PAYLOAD/server/$artifact"
  mkdir -p "$(dirname "$target")"
  install -m 0755 "$built" "$target"
  printf 'ADDON_BUILT %s %s\n' "$name" "$(sha256sum "$target" | awk '{print $1}')"
done < "$WORK/addons.tsv"

log 'Verify the Bionic kerberos addon and drop the upstream glibc copy'
KERBEROS_ADDON="$PAYLOAD/server/node_modules/kerberos/build/Release/kerberos.node"
[[ -f "$KERBEROS_ADDON" ]] || fail 'kerberos addon missing from the staged server tree'
if readelf --version-info "$KERBEROS_ADDON" 2>/dev/null | grep -q 'GLIBC_'; then
  fail 'kerberos addon contains glibc symbol versions'
fi
# Every library the addon needs must be resolvable on the device: a Bionic
# core library, a public Android platform library or a shared object provided
# by the Termux prefix. The core libraries and liblog.so are platform
# libraries: the Termux prefix ships none of them, the device provides them in
# /system/lib64. Node's Android common.gypi adds "-llog" to every addon link
# line, so liblog.so is a regular dependency of every addon built here.
ANDROID_SYSTEM_LIB_DIR="$(bionic_android_system_lib_dir "$TERMUX_SYSTEM_PREFIX")" ||
  fail 'Android platform library directory not found (expected /system/lib64 or $PREFIX/opt/aosp/lib64)'
kerberos_needed="$(readelf -d "$KERBEROS_ADDON" | sed -n 's/.*Shared library: \[\(.*\)\].*/\1/p')"
[[ -n "$kerberos_needed" ]] || fail 'kerberos addon declares no dynamic dependencies'
for library in $kerberos_needed; do
  origin=''
  status=0
  origin="$(bionic_library_origin "$library" "$TERMUX_PREFIX/lib" "$ANDROID_SYSTEM_LIB_DIR")" || status=$?
  if [[ "$status" -eq 0 ]]; then
    printf 'KERBEROS_LIBRARY %s %s\n' "$origin" "$library"
    continue
  fi
  case "$status" in
    2) fail "kerberos addon requires the Android platform library $library, which is missing from $ANDROID_SYSTEM_LIB_DIR" ;;
    *) fail "kerberos addon requires a library that neither the Termux prefix nor the Android platform provides: $library (searched $TERMUX_PREFIX/lib and $ANDROID_SYSTEM_LIB_DIR)" ;;
  esac
done
printf 'KERBEROS_NEEDED %s\n' "$kerberos_needed"
KERBEROS_OBJTARGET="$PAYLOAD/server/node_modules/kerberos/build/Release/obj.target/kerberos.node"
if [[ -e "$KERBEROS_OBJTARGET" ]]; then
  rm -f "$KERBEROS_OBJTARGET"
  printf 'REMOVED_UPSTREAM_GLIBC_ARTIFACT %s\n' "$KERBEROS_OBJTARGET"
fi
for soname in libgssapi_krb5.so.2 libkrb5.so.3; do
  [[ -e "$TERMUX_PREFIX/lib/$soname" ]] || fail "Termux krb5 runtime library missing: $soname"
done
# The addon must actually link the GSS library. Without it the build file
# selected no platform sources at all, the addon compiled without its Kerberos
# implementation and failed later at load time with an undefined C++ symbol.
bionic_library_is_needed libgssapi_krb5.so.2 "$kerberos_needed" ||
  fail "kerberos addon does not link the Termux GSS library libgssapi_krb5.so.2"

log 'Build Rust vsda N-API adapter'
VSDA_ROOT="$ROOT/native/vsda-rs"
[[ -f "$VSDA_ROOT/Cargo.lock" ]] || fail 'vsda Cargo.lock missing'
python3 - "$VSDA_ROOT/Cargo.toml" "$PAYLOAD/server/node_modules/vsda/package.json" <<'PY'
import json,pathlib,re,sys
cargo=pathlib.Path(sys.argv[1]).read_text()
package=json.load(open(sys.argv[2]))
if not re.search(r'^name\s*=\s*"vsda"$',cargo,re.M) or not re.search(r'^version\s*=\s*"1\.4\.4"$',cargo,re.M):
    raise SystemExit('vsda Cargo package identity/version mismatch')
if package.get('name')!='vsda' or package.get('version')!='1.4.4':
    raise SystemExit(f"VS Code server vsda package identity mismatch: {package.get('name')}@{package.get('version')}")
PY
cargo test --locked --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo build --locked --release --bin vsda-cli \
  --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo check --locked --features napi --lib \
  --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo build --locked --release --features napi --lib \
  --manifest-path "$VSDA_ROOT/Cargo.toml"
VSDA_TARGET="$CARGO_TARGET_DIR/release/vsda.node"
install -d "$PAYLOAD/server/node_modules/vsda/build/Release"
install -m 0755 "$CARGO_TARGET_DIR/release/libvsda.so" "$VSDA_TARGET"
install -m 0755 "$VSDA_TARGET" "$PAYLOAD/server/node_modules/vsda/build/Release/vsda.node"
VSDA_CLI="$CARGO_TARGET_DIR/release/vsda-cli" node "$ROOT/tests/native/vsda-napi-smoke.cjs" "$PAYLOAD/server/node_modules/vsda/build/Release/vsda.node"

# The hash comparison must run after every addon reached its final state: the
# Rust build above replaces the upstream vsda module with the Bionic one, and
# the upstream archive ships a prebuilt glibc vsda.node that would otherwise
# be compared instead.
log 'Verify every built native addon against the pinned manifest hash'
python3 "$ROOT/ci/verify-addon-hashes.py" \
  --manifest "$ROOT/runtime/manifest/addons.json" \
  --server-root "$PAYLOAD/server" \
  --mode "$ADDON_HASH_MODE" ||
  fail "the built native addons do not match the pinned manifest hashes"

log 'Stage the exact Bionic runtime'
install -m 0755 "$NODE" "$PAYLOAD/runtime/bin/node"
python3 - "$ROOT/runtime/manifest/runtime.json" "$WORK/toolchain" "$PAYLOAD/runtime/lib" <<'PY'
import json,pathlib,shutil,sys
manifest=json.loads(pathlib.Path(sys.argv[1]).read_text())
root=pathlib.Path(sys.argv[2]); out=pathlib.Path(sys.argv[3]); prefix=root/'data/data/com.termux/files/usr'
for item in manifest['bundled_libraries']:
    matches=list(prefix.rglob(item['name']))
    if len(matches)!=1: raise SystemExit(f"expected exactly one {item['name']}, found {len(matches)}")
    shutil.copy2(matches[0],out/item['name'])
PY
install -m 0644 "$ROOT/runtime/platform-linux-quiet.cjs" "$PAYLOAD/runtime/platform-linux-quiet.cjs"
install -m 0644 "$ROOT/runtime/bionic-watcher-fallback.cjs" "$PAYLOAD/runtime/bionic-watcher-fallback.cjs"
rm -f "$PAYLOAD/server/node"
ln -s ../runtime/bin/node "$PAYLOAD/server/node"

log 'Verify every policy-declared Bionic replacement in the final server payload'
replacement_verify_args=(--verify-replacements)
if [[ "$ADDON_HASH_MODE" == bootstrap ]]; then
  replacement_verify_args+=(--bootstrap)
fi
python3 "$ROOT/ci/native-artifact-policy.py" \
  "$PAYLOAD/server" \
  --policy "$ROOT/runtime/manifest/native-artifacts.json" \
  --replacement-root "$PAYLOAD" \
  "${replacement_verify_args[@]}"

log 'Ensure parcel watcher resolves the locally built Bionic module'
for libc_variant in glibc musl; do
  optional_package="$PAYLOAD/server/node_modules/@parcel/watcher-linux-arm64-$libc_variant"
  if [[ -e "$optional_package" ]]; then
    rm -rf "$optional_package"
    printf 'REMOVED_INCOMPATIBLE_PARCEL_PREBUILD %s\n' "$libc_variant"
  fi
done

log 'Verify final server ELF inventory after all removals and replacements'
python3 "$ROOT/ci/native-artifact-policy.py" \
  "$PAYLOAD/server" \
  --policy "$ROOT/runtime/manifest/native-artifacts.json" \
  --replacement-root "$PAYLOAD" \
  --exclusions-manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" \
  --verify-final

log 'Run addon smoke tests with the staged Node and ICU libraries'
(cd "$PAYLOAD/server" && \
  LD_LIBRARY_PATH="$PAYLOAD/runtime/lib:$TERMUX_PREFIX/lib" \
  NODE_OPTIONS="--require=$PAYLOAD/runtime/platform-linux-quiet.cjs --require=$PAYLOAD/runtime/bionic-watcher-fallback.cjs" \
  "$PAYLOAD/runtime/bin/node" "$ROOT/ci/smoke-addons.cjs")

log 'Inspect every ELF in the complete staged runtime for glibc dependencies'
bash "$ROOT/ci/check-bionic-elf.sh" "$PAYLOAD"
log 'Report legacy ICU symbol references without suppressing unresolved warnings'
python3 "$ROOT/ci/audit-icu-symbols.py" "$PAYLOAD" | tee "$WORK/icu-symbol-report.txt"

log 'Final verification: excluded extensions are absent from the packaged server'
python3 "$ROOT/ci/bionic-extension-exclusions.py" \
  "$PAYLOAD/server" \
  --manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" \
  --verify

log 'Build the actual installable Termux .deb'
BOOTSTRAP_SUFFIX=
if [[ "$ADDON_HASH_MODE" == bootstrap ]]; then BOOTSTRAP_SUFFIX=~bootstrap; fi
# The packaging stage transforms the staged server tree in place, so it must
# run exactly once per stage: a second invocation would compare the already
# transformed server-main.js against the patch chain hash. The upgrade and
# rollback test package is therefore produced by the same packaging
# invocation. The second version sorts above the candidate and below the
# release version, so the device can perform a real upgrade and a rollback.
# The upgrade and rollback test package is produced in both build modes:
# the pipeline contract compares it between the two independent builds and
# ships it next to the candidate. In a bootstrap build it sorts above the
# bootstrap candidate and below the release version; in a release build it
# sorts below the release candidate, so the device installs it first and
# then upgrades to the release package.
UPGRADE_TEST_VERSION="${SERVER_VERSION}-1~bootstrap2"
ADDON_HASH_MODE="$ADDON_HASH_MODE" \
PACKAGE_VERSION="${PACKAGE_VERSION:-${SERVER_VERSION}-1${BOOTSTRAP_SUFFIX}}" \
UPGRADE_TEST_VERSION="$UPGRADE_TEST_VERSION" \
STAGE_ROOT="$STAGE" OUT_DIR="$OUT" \
  bash "$ROOT/packaging/build-deb.sh"

log 'Install, verify and remove the generated .deb in Termux'
mapfile -t PACKAGE_FILES < <(find "$OUT" -maxdepth 1 -type f -name '*.deb' -print)
[[ "${#PACKAGE_FILES[@]}" -eq 1 ]] || fail "expected exactly one installable .deb in OUT_DIR, found ${#PACKAGE_FILES[@]}"
PACKAGE_FILE="${PACKAGE_FILES[0]}"
HOME_SERVER_DIR="$HOME/.vscode-server"
HOME_SERVER_KIND=absent
PRESERVE_SENTINEL=
HOME_SERVER_LINK_TARGET=
HOME_SERVER_FILE_SHA256=
if [[ -L "$HOME_SERVER_DIR" ]]; then
  HOME_SERVER_KIND=symlink
  HOME_SERVER_LINK_TARGET="$(readlink "$HOME_SERVER_DIR")"
elif [[ -d "$HOME_SERVER_DIR" ]]; then
  HOME_SERVER_KIND=directory
  PRESERVE_SENTINEL="$HOME_SERVER_DIR/.vscode-server-bionic-preserve-$$"
  [[ ! -e "$PRESERVE_SENTINEL" && ! -L "$PRESERVE_SENTINEL" ]] || fail 'preservation sentinel path already exists in ~/.vscode-server'
  printf 'preserve-existing-user-state\n' > "$PRESERVE_SENTINEL"
elif [[ -e "$HOME_SERVER_DIR" ]]; then
  HOME_SERVER_KIND=file
  HOME_SERVER_FILE_SHA256="$(sha256sum "$HOME_SERVER_DIR" | awk '{print $1}')"
fi
unset NODE_OPTIONS

dpkg -i "$PACKAGE_FILE"
case "$HOME_SERVER_KIND" in
  directory) [[ -f "$PRESERVE_SENTINEL" ]] || fail 'package installation modified existing ~/.vscode-server state' ;;
  symlink) [[ -L "$HOME_SERVER_DIR" && "$(readlink "$HOME_SERVER_DIR")" == "$HOME_SERVER_LINK_TARGET" ]] || fail 'package installation modified existing ~/.vscode-server symlink' ;;
  file) [[ "$(sha256sum "$HOME_SERVER_DIR" | awk '{print $1}')" == "$HOME_SERVER_FILE_SHA256" ]] || fail 'package installation modified existing ~/.vscode-server file' ;;
  absent) [[ ! -e "$HOME_SERVER_DIR" ]] || fail 'package installation created ~/.vscode-server unexpectedly' ;;
esac
PACKAGE_ROOT="$TERMUX_PREFIX/lib/vscode-server-bionic"
for package_data_path in "$PACKAGE_ROOT" "$PACKAGE_ROOT/.vscode-server" "$PACKAGE_ROOT/.vscode-server/data"; do
  [[ ! -L "$package_data_path" ]] || fail "package data path is a symlink; refusing preservation test: $package_data_path"
done
PACKAGE_DATA_SENTINEL="$PACKAGE_ROOT/.vscode-server/data/bionic-preserve-sentinel"
[[ ! -e "$PACKAGE_DATA_SENTINEL" && ! -L "$PACKAGE_DATA_SENTINEL" ]] || fail 'package data preservation sentinel already exists'
mkdir -p "${PACKAGE_DATA_SENTINEL%/*}"
printf 'preserve-package-data\n' > "$PACKAGE_DATA_SENTINEL"
INSTALLED_NODE="$TERMUX_PREFIX/lib/vscode-server-bionic/.vscode-server/bin/$SERVER_COMMIT/node"
[[ -x "$INSTALLED_NODE" ]] || fail 'installed Remote-SSH Node launcher missing'
[[ "$("$INSTALLED_NODE" --version)" == "v$NODE_VERSION" ]] || fail 'installed package Node version mismatch'
[[ "$("$INSTALLED_NODE" -p 'process.platform')" == "linux" ]] || fail 'installed package platform shim failed'
[[ "$("$INSTALLED_NODE" -p 'process.env.VSCODE_AGENT_FOLDER')" == "$TERMUX_PREFIX/lib/vscode-server-bionic/.vscode-server" ]] || fail 'installed package did not isolate VSCODE_AGENT_FOLDER from ~/.vscode-server'
dpkg -r vscode-server-bionic
[[ ! -e "$TERMUX_PREFIX/lib/vscode-server-bionic/.vscode-server/bin/$SERVER_COMMIT" ]] || fail 'package removal left the packaged server tree behind'
[[ ! -e "$TERMUX_PREFIX/bin/code-server-bionic" ]] || fail 'package removal left the command wrapper behind'
[[ -f "$PACKAGE_DATA_SENTINEL" ]] || fail 'dpkg removal deleted user data under the package-owned VSCODE_AGENT_FOLDER'
case "$HOME_SERVER_KIND" in
  directory) [[ -f "$PRESERVE_SENTINEL" ]] || fail 'package removal modified existing ~/.vscode-server state' ;;
  symlink) [[ -L "$HOME_SERVER_DIR" && "$(readlink "$HOME_SERVER_DIR")" == "$HOME_SERVER_LINK_TARGET" ]] || fail 'package removal modified existing ~/.vscode-server symlink' ;;
  file) [[ "$(sha256sum "$HOME_SERVER_DIR" | awk '{print $1}')" == "$HOME_SERVER_FILE_SHA256" ]] || fail 'package removal modified existing ~/.vscode-server file' ;;
  absent) [[ ! -e "$HOME_SERVER_DIR" ]] || fail 'package removal created ~/.vscode-server unexpectedly' ;;
esac
rm -f "$PACKAGE_DATA_SENTINEL"
if [[ -n "$PRESERVE_SENTINEL" ]]; then rm -f "$PRESERVE_SENTINEL"; fi

log 'Write deterministic build provenance'
mapfile -t PACKAGE_FILES < <(find "$OUT" -maxdepth 1 -type f -name '*.deb' -print)
[[ "${#PACKAGE_FILES[@]}" -eq 1 ]] || fail "expected exactly one installable .deb in OUT_DIR, found ${#PACKAGE_FILES[@]}"
PACKAGE_FILE="${PACKAGE_FILES[0]}"
SERVER_ARCHIVE_SHA256="$(sha256sum "$WORK/downloads/vscode-server-linux-arm64.tar.gz" | awk '{print $1}')"
PACKAGE_SHA256="$(sha256sum "$PACKAGE_FILE" | awk '{print $1}')"
{
  printf 'source_commit=%s\n' "$SOURCE_COMMIT"
  printf 'source_worktree_clean=true\n'
  printf 'addon_hash_mode=%s\n' "$ADDON_HASH_MODE"
  printf 'source_date_epoch=%s\n' "$SOURCE_DATE_EPOCH"
  printf 'server_version=%s\n' "$SERVER_VERSION"
  printf 'server_commit=%s\n' "$SERVER_COMMIT"
  printf 'server_archive_sha256=%s\n' "$SERVER_ARCHIVE_SHA256"
  printf 'server_archive_sha256_status=%s\n' "$(get_toolchain server_archive sha256_status)"
  printf 'termux_image=%s\n' "$TERMUX_IMAGE_REF"
  printf 'node_version=%s\n' "$NODE_VERSION"
  printf 'node_sha256=%s\n' "$EXPECTED_NODE_SHA"
  printf 'icu_version=%s\n' "$ICU_VERSION"
  printf 'getconf_version=%s\n' "$GETCONF_VERSION"
  printf 'getconf_long_bit=%s\n' "$(getconf LONG_BIT)"
  printf 'icu_symbol_report_sha256=%s\n' "$(sha256sum "$WORK/icu-symbol-report.txt" | awk '{print $1}')"
  printf 'npm_bootstrap_version=%s\n' "$NPM_BOOTSTRAP_VERSION"
  printf 'npm_cli_version=%s\n' "$NPM_CLI_VERSION"
  printf 'npm_cli_commit=%s\n' "$NPM_CLI_COMMIT"
  printf 'node_gyp_version=%s\n' "$NODE_GYP_VERSION"
  printf 'clang_version=%s\n' "$CLANG_VERSION"
  printf 'clang_banner_version=%s\n' "$CLANG_BANNER_VERSION"
  printf 'rustc_version=%s\n' "$RUST_VERSION"
  printf 'cargo_version=%s\n' "$(cargo --version | awk '{print $2}')"
  printf 'dpkg_deb_version=%s\n' "$(dpkg-deb --version | awk 'NR==1 {print $(NF-1)}')"
  printf 'git_version=%s\n' "$(git --version | awk '{print $3}')"
  printf 'curl_version=%s\n' "$(curl --version | awk 'NR==1 {print $2}')"
  printf 'python_version=%s\n' "$PYTHON_VERSION"
  printf 'cmake_version=%s\n' "$CMAKE_VERSION"
  printf 'make_version=%s\n' "$MAKE_VERSION"
  printf 'package_file=%s\n' "$(basename "$PACKAGE_FILE")"
  printf 'package_sha256=%s\n' "$PACKAGE_SHA256"
  printf 'upstream_lock_sha256=%s\n' "$(sha256sum "$ROOT/dependencies/upstream.lock.json" | awk '{print $1}')"
  printf 'runtime_manifest_sha256=%s\n' "$(sha256sum "$ROOT/runtime/manifest/runtime.json" | awk '{print $1}')"
  printf 'addons_manifest_sha256=%s\n' "$(sha256sum "$ROOT/runtime/manifest/addons.json" | awk '{print $1}')"
  printf 'patches_manifest_sha256=%s\n' "$(sha256sum "$ROOT/runtime/manifest/patches.json" | awk '{print $1}')"
  printf 'bionic_extension_exclusions_sha256=%s\n' "$(sha256sum "$ROOT/runtime/manifest/bionic-extension-exclusions.json" | awk '{print $1}')"
  printf 'extension_signature_policy_sha256=%s\n' "$(sha256sum "$ROOT/ci/bionic-extension-signatures.py" | awk '{print $1}')"
  printf 'native_artifact_policy_sha256=%s\n' "$(sha256sum "$ROOT/runtime/manifest/native-artifacts.json" | awk '{print $1}')"
  printf 'toolchain_lock_sha256=%s\n' "$(sha256sum "$TOOLCHAIN_LOCK" | awk '{print $1}')"
  printf '\n[runtime_libraries]\n'
  python3 - "$ROOT/runtime/manifest/runtime.json" "$PAYLOAD/runtime/lib" <<'PY'
import hashlib,json,pathlib,sys
manifest=json.load(open(sys.argv[1]))
root=pathlib.Path(sys.argv[2])
for item in manifest['bundled_libraries']:
    p=root/item['name']
    print(f"{item['name']}={hashlib.sha256(p.read_bytes()).hexdigest()}")
PY
  printf '\n[native_modules]\n'
  python3 - "$ROOT/runtime/manifest/addons.json" "$PAYLOAD/server" <<'PY'
import hashlib,json,pathlib,sys
manifest=json.load(open(sys.argv[1]))
root=pathlib.Path(sys.argv[2])
for addon in manifest['addons']:
    p=root/addon['artifact']
    print(f"{addon['name']}={hashlib.sha256(p.read_bytes()).hexdigest()}")
PY
  printf '\n[upstream_source_pins]\n'
  python3 - "$ROOT/dependencies/upstream.lock.json" <<'PY'
import json,sys
lock=json.load(open(sys.argv[1]))
for dep in lock['dependencies']:
    pin=dep.get('commit') or dep.get('integrity')
    print(f"{dep['name']}={pin}")
PY
} > "$OUT/build-info.txt"
cp "$WORK/icu-symbol-report.txt" "$OUT/icu-symbol-report.txt"
python3 - "$ROOT/runtime/manifest/addons.json" "$PAYLOAD/server" > "$OUT/addon-output-hashes.json" <<'PY'
import hashlib,json,pathlib,sys
manifest=json.loads(pathlib.Path(sys.argv[1]).read_text())
root=pathlib.Path(sys.argv[2])
items=[]
for addon in manifest["addons"]:
    path=root/addon["artifact"]
    if not path.is_file(): raise SystemExit(f"missing built addon: {addon['name']}")
    items.append({"name":addon["name"],"version":addon["version"],"artifact":addon["artifact"],"sha256":hashlib.sha256(path.read_bytes()).hexdigest()})
print(json.dumps({"schema_version":1,"addons":items},indent=2,sort_keys=True))
PY

log 'Final artifact inventory'
sha256sum "$PACKAGE_FILE" "$OUT/build-info.txt"
