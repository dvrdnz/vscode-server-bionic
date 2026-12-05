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
[[ "$ADDON_HASH_MODE" == auto || "$ADDON_HASH_MODE" == bootstrap || "$ADDON_HASH_MODE" == candidate || "$ADDON_HASH_MODE" == release ]] || { printf "ERROR: ADDON_HASH_MODE must be auto, bootstrap, candidate or release\\n" >&2; exit 1; }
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


need realpath
need sha256sum
source "$ROOT/ci/build-path-guards.sh"
source "$ROOT/ci/toolchain-lock.sh"
source "$ROOT/ci/termux-toolchain-bootstrap.sh"
vscode_bionic_verify_toolchain_lock "$TOOLCHAIN_LOCK"
TERMUX_IMAGE_REF="$(vscode_bionic_get_termux_image_ref "$TOOLCHAIN_LOCK")"
RUST_STD_ANDROID_VERSION="$(vscode_bionic_get_rust_std_version "$TOOLCHAIN_LOCK")"
GETCONF_VERSION="$(vscode_bionic_lock_get_string "$TOOLCHAIN_LOCK" termux_packages getconf)"
[[ "$GETCONF_VERSION" =~ ^[0-9]+\.[0-9]+-[0-9]+$ ]] || fail "invalid pinned getconf package version: $GETCONF_VERSION"
vscode_bionic_require_termux_container "$TERMUX_IMAGE_REF"
vscode_bionic_guard_paths "$ROOT" "$TERMUX_SYSTEM_PREFIX" "$TMPDIR" "$WORK" "$STAGE" "$OUT"
mkdir -p "$TMPDIR"
vscode_bionic_bootstrap_termux_toolchain "$ROOT" "$TERMUX_SYSTEM_PREFIX" "$TOOLCHAIN_LOCK" "getconf=$GETCONF_VERSION"
NODE_VERSION="$VSCODE_BIONIC_NODE_VERSION"
ICU_VERSION="$VSCODE_BIONIC_ICU_VERSION"
NPM_BOOTSTRAP_VERSION="$VSCODE_BIONIC_NPM_VERSION"
KRB5_VERSION="$VSCODE_BIONIC_KRB5_VERSION"
CLANG_VERSION="$VSCODE_BIONIC_CLANG_VERSION"
CLANG_BANNER_VERSION="$VSCODE_BIONIC_CLANG_BANNER_VERSION"
RUST_VERSION="$VSCODE_BIONIC_RUST_VERSION"
PYTHON_VERSION="$VSCODE_BIONIC_PYTHON_VERSION"
CMAKE_VERSION="$VSCODE_BIONIC_CMAKE_VERSION"
MAKE_VERSION="$VSCODE_BIONIC_MAKE_VERSION"
RUST_STD_ANDROID_VERSION="$VSCODE_BIONIC_RUST_STD_ANDROID_VERSION"
need python3
log 'Validate source manifests'
python3 "$ROOT/tools/validate_manifests.py"

# Resolve identity and all release-bound manifests from one catalog entry.
# An explicit SERVER_RELEASE_VERSION selects a non-default complete release;
# an unset value preserves the catalog's default release.
SERVER_RELEASE_ARGS=()
if [[ -n "${SERVER_RELEASE_VERSION:-}" ]]; then
  SERVER_RELEASE_ARGS=(--version "$SERVER_RELEASE_VERSION")
fi
SERVER_RELEASE_METADATA="$(python3 "$ROOT/ci/server_release_catalog.py" \
  --catalog "$ROOT/runtime/manifest/server-releases.json" \
  "${SERVER_RELEASE_ARGS[@]}")" || fail 'cannot resolve selected server release'
SERVER_RELEASES_METADATA="$(python3 "$ROOT/ci/server_release_catalog.py" \
  --catalog "$ROOT/runtime/manifest/server-releases.json" \
  --all-complete)" || fail 'cannot resolve complete server release set'
mapfile -t SERVER_RELEASE_FIELDS < <(printf '%s\n' "$SERVER_RELEASE_METADATA")
[[ "${#SERVER_RELEASE_FIELDS[@]}" -eq 7 ]] || fail 'selected server release metadata is incomplete'
SERVER_RELEASE_VERSION="${SERVER_RELEASE_FIELDS[0]}"
SERVER_VERSION="$SERVER_RELEASE_VERSION"
SERVER_COMMIT="${SERVER_RELEASE_FIELDS[1]}"
SERVER_ARCHIVE_SHA_EXPECTED="${SERVER_RELEASE_FIELDS[2]}"
SERVER_ARCHIVE_SHA_STATUS="${SERVER_RELEASE_FIELDS[3]}"
PATCHES_MANIFEST="$ROOT/${SERVER_RELEASE_FIELDS[4]}"
NATIVE_ARTIFACTS_MANIFEST="$ROOT/${SERVER_RELEASE_FIELDS[5]}"
EXTENSION_EXCLUSIONS_MANIFEST="$ROOT/${SERVER_RELEASE_FIELDS[6]}"
NPM_CLI_COMMIT="$(get_toolchain npm_cli commit)"
NPM_CLI_VERSION="$(get_toolchain npm_cli version)"
NODE_GYP_VERSION="$(get_toolchain npm_cli node_gyp_version)"

for c in curl sha256sum dpkg-deb git python3 tar openssl node npm cargo rustc clang clang++ make cmake readelf dpkg-query od awk base64; do need "$c"; done
[[ "$(dpkg --print-architecture)" == aarch64 ]] || fail "Termux build container architecture must be aarch64"

if [[ "$ADDON_HASH_MODE" == auto ]]; then
  ADDON_HASH_MODE="$(python3 - "$ROOT/runtime/manifest/addons.json" "$ROOT" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[2])
addons = json.loads(pathlib.Path(sys.argv[1]).read_text())["addons"]
pending = [a.get("sha256") is None for a in addons]
if not addons:
    raise SystemExit("addon manifest is empty")
releases = json.loads((root / "runtime/manifest/server-releases.json").read_text())["releases"]
complete = [r for r in releases if r.get("manifest_status") == "complete"]
if not complete:
    raise SystemExit("server release catalog has no complete releases")
readiness = [json.loads((root / r["manifests"]["native_artifacts"]).read_text()).get("release_ready") for r in complete]
if any(value not in (True, False) for value in readiness):
    raise SystemExit("every complete native-artifact manifest must declare boolean release_ready")
if all(pending):
    if any(readiness):
        raise SystemExit("bootstrap mode cannot coexist with a release-ready server manifest")
    print("bootstrap")
elif not any(pending):
    print("release" if all(readiness) else "candidate")
else:
    raise SystemExit("mixed addon hash state: either all outputs must be pending or all pinned")
PY
  )" || fail "cannot resolve addon hash mode"
fi
python3 - "$ROOT/runtime/manifest/addons.json" "$ROOT" "$ADDON_HASH_MODE" <<'PY'
import json, pathlib, sys
addons = json.loads(pathlib.Path(sys.argv[1]).read_text())["addons"]
root = pathlib.Path(sys.argv[2])
pending = [a["name"] for a in addons if a.get("sha256") is None]
releases = json.loads((root / "runtime/manifest/server-releases.json").read_text())["releases"]
complete = [r for r in releases if r.get("manifest_status") == "complete"]
readiness = [json.loads((root / r["manifests"]["native_artifacts"]).read_text()).get("release_ready") for r in complete]
mode = sys.argv[3]
if not complete or any(value not in (True, False) for value in readiness):
    raise SystemExit("complete server releases must all declare native release_ready booleans")
if mode == "bootstrap" and (len(pending) != len(addons) or any(readiness)):
    raise SystemExit("bootstrap mode requires all addon hashes pending and every native release gate closed")
if mode == "candidate" and (pending or all(readiness)):
    raise SystemExit("candidate mode requires all addon hashes pinned and at least one native release gate closed")
if mode == "release" and (pending or not all(readiness)):
    raise SystemExit("release mode requires all addon hashes pinned and every native release gate open")
PY
printf "ADDON_HASH_MODE=%s\n" "$ADDON_HASH_MODE"

log 'Check assembly-specific getconf contract'
[[ "$(dpkg-query -W -f='${Version}' getconf)" == "$GETCONF_VERSION" ]] || fail 'getconf package version mismatch'
[[ "$(getconf LONG_BIT)" == 64 ]] || fail 'getconf LONG_BIT must report 64 for the AArch64 target'

mkdir -p "$OUT"
if find "$OUT" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
  fail "OUT_DIR must be empty before a build to prevent stale package reuse: $OUT"
fi
rm -rf "$WORK" "$STAGE"
mkdir -p "$WORK/downloads" "$WORK/toolchain" "$WORK/sources" \
  "$STAGE/lib/vscode-server-bionic/runtime/bin" \
  "$STAGE/lib/vscode-server-bionic/runtime/lib" \
  "$STAGE/lib/vscode-server-bionic/.vscode-server/bin" \
  "$STAGE/lib/vscode-server-bionic/shared-addons"
PAYLOAD="$STAGE/lib/vscode-server-bionic"
SERVER_ROOTS=()
SERVER_COMMITS=()
while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
  [[ -n "$release_version" && -n "$release_commit" ]] || fail 'invalid complete server release catalog row'
  SERVER_ROOTS+=("$PAYLOAD/.vscode-server/bin/$release_commit")
  SERVER_COMMITS+=("$release_commit")
done <<< "$SERVER_RELEASES_METADATA"
[[ "${#SERVER_ROOTS[@]}" -gt 0 ]] || fail 'complete server release set is empty'
SERVER_ROOT="$PAYLOAD/.vscode-server/bin/$SERVER_COMMIT"

log 'Download and verify exact Node and ICU .deb inputs'
python3 - "$ROOT/runtime/manifest/runtime.json" > "$WORK/runtime-packages.tsv" <<'PY'
import json,sys
m=json.load(open(sys.argv[1]))
r=m['runtime']['source']
# The pinned Node package version is no longer published in the canonical
# Termux repository. The verification download therefore has to use the
# pinned snapshot mirror, the same source the shared toolchain bootstrap
# installs the package from.
mirror=r.get('download_mirror')
if not isinstance(mirror,str) or not mirror.startswith('https://') or '..' in mirror:
    raise SystemExit('runtime manifest contains an invalid Node package mirror URL')
print('\t'.join(['nodejs-lts',mirror,r['package_file'],r['package_version'],r['package_architecture'],r['package_sha256']]))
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

log 'Download, patch and apply native policies for every complete server release'
while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
  [[ "$release_archive_status" == verified ]] || fail "$release_version archive digest is not verified"
  server_root="$PAYLOAD/.vscode-server/bin/$release_commit"
  archive="$WORK/downloads/vscode-server-linux-arm64-${release_version}.tar.gz"
  extracted="$WORK/server-extracted-$release_commit"
  patch_staging="$WORK/patched-server-files-$release_commit"
  [[ ! -e "$server_root" && ! -L "$server_root" ]] || fail "server destination already exists: $server_root"

  log "Download and verify official VS Code Server $release_version archive"
  server_url="https://update.code.visualstudio.com/commit:${release_commit}/server-linux-arm64/stable"
  curl --fail --location --retry 3 --retry-all-errors "$server_url" --output "$archive"
  actual_archive_sha="$(sha256sum "$archive" | awk '{print $1}')"
  [[ "$actual_archive_sha" == "$release_archive_sha" ]] || fail "$release_version archive SHA-256 mismatch: expected $release_archive_sha got $actual_archive_sha"
  python3 "$ROOT/ci/extract-server.py" "$archive" "$extracted"
  python3 - "$extracted" "$server_root" "$release_commit" "$release_version" <<'PY'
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
dest.parent.mkdir(parents=True, exist_ok=True)
shutil.copytree(server,dest,symlinks=True)
print(f'SERVER_ARCHIVE_OK version={version} commit={commit}')
PY
  python3 "$ROOT/ci/verify-server-abi.py" \
    --server-root "$server_root" \
    --version "$release_version" \
    --commit "$release_commit" \
    --node-target "$NODE_VERSION"

  log "Apply release-bound exact-byte patches for $release_version"
  python3 "$ROOT/tools/apply_patches.py" \
    --server-root "$server_root" \
    --manifest "$ROOT/$release_patches" \
    --patch-dir "$ROOT/dependencies/patches" \
    --repo-root "$ROOT" \
    --staging-dir "$patch_staging"
  cp -a "$patch_staging/." "$server_root/"

  log "Exclude reviewed extensions from $release_version"
  python3 "$ROOT/ci/bionic-extension-exclusions.py" \
    "$server_root" \
    --manifest "$ROOT/$release_exclusions" \
    --release-version "$release_version" \
    --apply
  python3 "$ROOT/ci/bionic-extension-exclusions.py" \
    "$server_root" \
    --manifest "$ROOT/$release_exclusions" \
    --release-version "$release_version" \
    --verify

  log "Apply upstream native ELF policy for $release_version"
  python3 "$ROOT/ci/native-artifact-policy.py" \
    "$server_root" \
    --policy "$ROOT/$release_native" \
    --release-version "$release_version" \
    --replacement-root "$PAYLOAD" \
    --exclusions-manifest "$ROOT/$release_exclusions" \
    --apply --bootstrap
done <<< "$SERVER_RELEASES_METADATA"

[[ -d "$SERVER_ROOT" ]] || fail "selected server $SERVER_RELEASE_VERSION was not staged"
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

  for server_root in "${SERVER_ROOTS[@]}"; do
    target_package="$server_root/node_modules/$name"
    [[ -f "$target_package/package.json" ]] || fail "$name is absent from server release tree $server_root"
    python3 - "$target_package/package.json" "$name" "$version" "$server_root" <<'PY'
import json,sys
p=json.load(open(sys.argv[1]))
if p.get('name') != sys.argv[2] or p.get('version') != sys.argv[3]:
    raise SystemExit(f"server addon identity mismatch in {sys.argv[4]}: expected {sys.argv[2]}@{sys.argv[3]}, got {p.get('name')}@{p.get('version')}")
PY
  done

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
  target="$PAYLOAD/shared-addons/$artifact"
  mkdir -p "$(dirname "$target")"
  install -m 0755 "$built" "$target"
  printf 'ADDON_BUILT %s %s\n' "$name" "$(sha256sum "$target" | awk '{print $1}')"
done < "$WORK/addons.tsv"

log 'Verify the Bionic kerberos addon and drop the upstream glibc copy'
KERBEROS_ADDON="$PAYLOAD/shared-addons/node_modules/kerberos/build/Release/kerberos.node"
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
for server_root in "${SERVER_ROOTS[@]}"; do
  KERBEROS_OBJTARGET="$server_root/node_modules/kerberos/build/Release/obj.target/kerberos.node"
  if [[ -e "$KERBEROS_OBJTARGET" ]]; then
    rm -f "$KERBEROS_OBJTARGET"
    printf 'REMOVED_UPSTREAM_GLIBC_ARTIFACT %s\n' "$KERBEROS_OBJTARGET"
  fi
done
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
python3 - "$VSDA_ROOT/Cargo.toml" "${SERVER_ROOTS[@]}" <<'PY'
import json,pathlib,re,sys
cargo=pathlib.Path(sys.argv[1]).read_text()
if not re.search(r'^name\s*=\s*"vsda"$',cargo,re.M) or not re.search(r'^version\s*=\s*"1\.4\.4"$',cargo,re.M):
    raise SystemExit('vsda Cargo package identity/version mismatch')
for server_root in map(pathlib.Path,sys.argv[2:]):
    package=json.loads((server_root/'node_modules/vsda/package.json').read_text())
    if package.get('name')!='vsda' or package.get('version')!='1.4.4':
        raise SystemExit(f"VS Code server vsda package identity mismatch in {server_root}: {package.get('name')}@{package.get('version')}")
PY
cargo test --locked --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo build --locked --release --bin vsda-cli \
  --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo check --locked --features napi --lib \
  --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo build --locked --release --features napi --lib \
  --manifest-path "$VSDA_ROOT/Cargo.toml"
VSDA_TARGET="$CARGO_TARGET_DIR/release/vsda.node"
install -d "$PAYLOAD/shared-addons/node_modules/vsda/build/Release"
install -m 0755 "$CARGO_TARGET_DIR/release/libvsda.so" "$VSDA_TARGET"
install -m 0755 "$VSDA_TARGET" "$PAYLOAD/shared-addons/node_modules/vsda/build/Release/vsda.node"
VSDA_CLI="$CARGO_TARGET_DIR/release/vsda-cli" node "$ROOT/tests/native/vsda-napi-smoke.cjs" "$PAYLOAD/shared-addons/node_modules/vsda/build/Release/vsda.node"

log 'Copy the single verified Bionic addon build into the server tree'
for server_root in "${SERVER_ROOTS[@]}"; do
  python3 - "$ROOT/runtime/manifest/addons.json" "$PAYLOAD/shared-addons" "$server_root" <<'PY'
import json, pathlib, shutil, sys
manifest = json.loads(pathlib.Path(sys.argv[1]).read_text())
source_root = pathlib.Path(sys.argv[2])
target_root = pathlib.Path(sys.argv[3])
for addon in manifest["addons"]:
    rel = pathlib.PurePosixPath(addon["artifact"])
    if rel.is_absolute() or ".." in rel.parts:
        raise SystemExit(f"unsafe addon artifact path: {addon['artifact']}")
    source = source_root.joinpath(*rel.parts)
    target = target_root.joinpath(*rel.parts)
    if not source.is_file() or source.is_symlink():
        raise SystemExit(f"missing regular shared addon build: {source}")
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)
    if source.read_bytes() != target.read_bytes():
        raise SystemExit(f"copied addon differs from shared build: {addon['name']} in {target_root}")
    print(f"SHARED_ADDON_STAGED {addon['name']} {target_root}")
PY
 done

# The hash comparison must run after every addon reached its final state: the
# Rust build above replaces the upstream vsda module with the Bionic one, and
# the upstream archive ships a prebuilt glibc vsda.node that would otherwise
# be compared instead.
log 'Verify every built native addon against the pinned manifest hash in every server tree'
while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
  python3 "$ROOT/ci/verify-addon-hashes.py" \
    --manifest "$ROOT/runtime/manifest/addons.json" \
    --server-root "$PAYLOAD/.vscode-server/bin/$release_commit" \
    --mode "$ADDON_HASH_MODE" ||
    fail "$release_version native addons do not match the pinned manifest hashes"
done <<< "$SERVER_RELEASES_METADATA"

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

log 'Install a relative symlink to the one shared Bionic Node runtime in every server tree'
replacement_verify_args=(--verify-replacements)
if [[ "$ADDON_HASH_MODE" == bootstrap || "$ADDON_HASH_MODE" == candidate ]]; then
  replacement_verify_args+=(--bootstrap)
fi
while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
  server_root="$PAYLOAD/.vscode-server/bin/$release_commit"
  rm -f "$server_root/node"
  ln -s ../../../runtime/bin/node "$server_root/node"
  python3 "$ROOT/ci/native-artifact-policy.py" \
    "$server_root" \
    --policy "$ROOT/$release_native" \
    --release-version "$release_version" \
    --replacement-root "$PAYLOAD" \
    "${replacement_verify_args[@]}"

done <<< "$SERVER_RELEASES_METADATA"

log 'Ensure parcel watcher resolves the locally built Bionic module in every server tree'
for server_root in "${SERVER_ROOTS[@]}"; do
  for libc_variant in glibc musl; do
    optional_package="$server_root/node_modules/@parcel/watcher-linux-arm64-$libc_variant"
    if [[ -e "$optional_package" ]]; then
      rm -rf "$optional_package"
      printf 'REMOVED_INCOMPATIBLE_PARCEL_PREBUILD %s\n' "$optional_package"
    fi
  done
done

log 'Verify final server ELF inventory for every release after all removals and replacements'
while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
  server_root="$PAYLOAD/.vscode-server/bin/$release_commit"
  python3 "$ROOT/ci/native-artifact-policy.py" \
    "$server_root" \
    --policy "$ROOT/$release_native" \
    --release-version "$release_version" \
    --replacement-root "$PAYLOAD" \
    --exclusions-manifest "$ROOT/$release_exclusions" \
    --verify-final
  log "Run addon smoke tests for server $release_version"
  (cd "$server_root" && \
    LD_LIBRARY_PATH="$PAYLOAD/runtime/lib:$TERMUX_PREFIX/lib" \
    NODE_OPTIONS="--require=$PAYLOAD/runtime/platform-linux-quiet.cjs --require=$PAYLOAD/runtime/bionic-watcher-fallback.cjs" \
    "$PAYLOAD/runtime/bin/node" "$ROOT/ci/smoke-addons.cjs")
  python3 "$ROOT/ci/bionic-extension-exclusions.py" \
    "$server_root" \
    --manifest "$ROOT/$release_exclusions" \
    --release-version "$release_version" \
    --verify
done <<< "$SERVER_RELEASES_METADATA"

log 'Inspect every ELF in the complete staged runtime for glibc dependencies'
bash "$ROOT/ci/check-bionic-elf.sh" "$PAYLOAD"
log 'Report legacy ICU symbol references without suppressing unresolved warnings'
python3 "$ROOT/ci/audit-icu-symbols.py" "$PAYLOAD" | tee "$WORK/icu-symbol-report.txt"

log 'Build the actual installable Termux .deb'
BOOTSTRAP_SUFFIX=
UPGRADE_TEST_SUFFIX=~bootstrap2
if [[ "$ADDON_HASH_MODE" == bootstrap ]]; then
  BOOTSTRAP_SUFFIX=~bootstrap
elif [[ "$ADDON_HASH_MODE" == candidate ]]; then
  BOOTSTRAP_SUFFIX=~candidate
  UPGRADE_TEST_SUFFIX=~candidate2
fi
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
BUNDLE_VERSION="$(python3 "$ROOT/ci/server_release_catalog.py" --bundle-version)" || fail 'cannot resolve multi-server bundle version'
UPGRADE_TEST_VERSION="${BUNDLE_VERSION}-1${UPGRADE_TEST_SUFFIX}"
ADDON_HASH_MODE="$ADDON_HASH_MODE" \
SERVER_RELEASE_VERSION="$SERVER_RELEASE_VERSION" \
PACKAGE_VERSION="${PACKAGE_VERSION:-${BUNDLE_VERSION}-1${BOOTSTRAP_SUFFIX}}" \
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
for release_root in "${SERVER_ROOTS[@]}"; do
  release_commit="${release_root##*/}"
  installed_root="$TERMUX_PREFIX/lib/vscode-server-bionic/.vscode-server/bin/$release_commit"
  installed_node="$installed_root/node"
  [[ -x "$installed_node" ]] || fail "installed Node launcher missing for $release_commit"
  [[ -f "$installed_root/out/server-main.js" ]] || fail "installed server-main.js missing for $release_commit"
  [[ "$("$installed_node" --version)" == "v$NODE_VERSION" ]] || fail "installed package Node version mismatch for $release_commit"
  [[ "$("$installed_node" -p 'process.platform')" == "linux" ]] || fail "installed package platform shim failed for $release_commit"
  [[ "$("$installed_node" -p 'process.env.VSCODE_AGENT_FOLDER')" == "$TERMUX_PREFIX/lib/vscode-server-bionic/.vscode-server" ]] || fail "installed package did not isolate VSCODE_AGENT_FOLDER for $release_commit"
done
dpkg -r vscode-server-bionic
for release_commit in "${SERVER_COMMITS[@]}"; do
  [[ ! -e "$TERMUX_PREFIX/lib/vscode-server-bionic/.vscode-server/bin/$release_commit" ]] || fail "package removal left server tree $release_commit behind"
done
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
SERVER_ARCHIVE_SHA256="$(sha256sum "$WORK/downloads/vscode-server-linux-arm64-${SERVER_VERSION}.tar.gz" | awk '{print $1}')"
PACKAGE_SHA256="$(sha256sum "$PACKAGE_FILE" | awk '{print $1}')"
{
  printf 'source_commit=%s\n' "$SOURCE_COMMIT"
  printf 'source_worktree_clean=true\n'
  printf 'addon_hash_mode=%s\n' "$ADDON_HASH_MODE"
  printf 'source_date_epoch=%s\n' "$SOURCE_DATE_EPOCH"
  printf 'server_version=%s\n' "$SERVER_VERSION"
  printf 'server_commit=%s\n' "$SERVER_COMMIT"
  printf 'bundle_version=%s\n' "$BUNDLE_VERSION"
  printf 'server_archive_sha256=%s\n' "$SERVER_ARCHIVE_SHA256"
  printf 'server_archive_sha256_status=%s\n' "$SERVER_ARCHIVE_SHA_STATUS"
  printf '\n[server_releases]\n'
  while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
    printf '%s=%s archive_sha256=%s archive_status=%s default=%s\n' "$release_version" "$release_commit" "$release_archive_sha" "$release_archive_status" "$release_default"
  done <<< "$SERVER_RELEASES_METADATA"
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
  printf 'patches_manifest_sha256=%s\n' "$(sha256sum "$PATCHES_MANIFEST" | awk '{print $1}')"
  printf 'bionic_extension_exclusions_sha256=%s\n' "$(sha256sum "$EXTENSION_EXCLUSIONS_MANIFEST" | awk '{print $1}')"
  printf '\n[release_manifests]\n'
  while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
    printf '%s.patches=%s\n' "$release_version" "$(sha256sum "$ROOT/$release_patches" | awk '{print $1}')"
    printf '%s.native_artifacts=%s\n' "$release_version" "$(sha256sum "$ROOT/$release_native" | awk '{print $1}')"
    printf '%s.extension_exclusions=%s\n' "$release_version" "$(sha256sum "$ROOT/$release_exclusions" | awk '{print $1}')"
  done <<< "$SERVER_RELEASES_METADATA"
  printf 'extension_signature_policy_sha256=%s\n' "$(sha256sum "$ROOT/ci/bionic-extension-signatures.py" | awk '{print $1}')"
  printf 'native_artifact_policy_sha256=%s\n' "$(sha256sum "$NATIVE_ARTIFACTS_MANIFEST" | awk '{print $1}')"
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
  python3 - "$ROOT/runtime/manifest/addons.json" "$PAYLOAD/shared-addons" <<'PY'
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
python3 - "$ROOT/runtime/manifest/addons.json" "$PAYLOAD/shared-addons" > "$OUT/addon-output-hashes.json" <<'PY'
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
