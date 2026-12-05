#!/data/data/com.termux/files/usr/bin/bash
set -Eeuo pipefail

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '\n==== %s ====\n' "$*"; }
need() { command -v "$1" >/dev/null 2>&1 || fail "required command missing: $1"; }

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
TMPDIR="${TMPDIR:-$PREFIX/tmp}"
export TMPDIR
WORK="${ADDON_WORK_DIR:-$TMPDIR/vscode-bionic-addon-build}"
OUTPUT="${ADDON_OUTPUT_DIR:-$WORK/shared-addons}"
LOCK="$ROOT/ci/toolchain.lock.json"
MANIFEST="$ROOT/runtime/manifest/addons.json"

[[ -n "${PREFIX:-}" && -d "$PREFIX/bin" ]] || fail "Termux PREFIX is not available: $PREFIX"
need realpath
need dpkg
[[ "$(uname -m)" == aarch64 ]] || fail "native addon build requires AArch64, got $(uname -m)"
[[ "$(dpkg --print-architecture)" == aarch64 ]] || fail "Termux package architecture must be aarch64"
[[ -d /system/lib64 ]] || fail 'Android platform libraries are not visible at /system/lib64'
[[ "$WORK" != / && "$OUTPUT" != / ]] || fail 'unsafe empty/root build path'
ROOT_REAL="$(realpath -m "$ROOT")"
WORK_REAL="$(realpath -m "$WORK")"
OUTPUT_REAL="$(realpath -m "$OUTPUT")"
case "$WORK_REAL" in "$ROOT_REAL"|"$ROOT_REAL"/*) fail 'addon work directory must be outside the source checkout' ;; esac
case "$OUTPUT_REAL" in "$ROOT_REAL"|"$ROOT_REAL"/*) fail 'addon output directory must be outside the source checkout' ;; esac
case "$ROOT_REAL/" in "$WORK_REAL/"*) fail 'addon work directory must not contain the source checkout' ;; esac
case "$ROOT_REAL/" in "$OUTPUT_REAL/"*) fail 'addon output directory must not contain the source checkout' ;; esac

source "$ROOT/ci/toolchain-lock.sh"
source "$ROOT/ci/termux-toolchain-bootstrap.sh"
source "$ROOT/ci/addon-library-policy.sh"

vscode_bionic_bootstrap_termux_toolchain "$ROOT" "$PREFIX" "$LOCK"
NODE_VERSION="$VSCODE_BIONIC_NODE_VERSION"
NPM_VERSION="$VSCODE_BIONIC_NPM_VERSION"
RUST_STD_ANDROID_VERSION="$VSCODE_BIONIC_RUST_STD_ANDROID_VERSION"

for command in python3 node npm git curl tar openssl sha256sum clang clang++ make cmake cargo rustc readelf dpkg-query base64; do
  need "$command"
done

get_lock() {
  python3 - "$LOCK" "$@" <<'LOCKPY'
import json,sys
value=json.load(open(sys.argv[1], encoding='utf-8'))
for key in sys.argv[2:]: value=value[key]
if value is None: raise SystemExit(1)
print(value)
LOCKPY
}

NPM_CLI_COMMIT="$(get_lock npm_cli commit)"
NPM_CLI_VERSION="$(get_lock npm_cli version)"
NODE_GYP_VERSION="$(get_lock npm_cli node_gyp_version)"

log 'Validate manifests and pinned addon output hashes'
python3 "$ROOT/tools/validate_manifests.py"
python3 - "$MANIFEST" <<'PY'
import json,pathlib,sys
items=json.loads(pathlib.Path(sys.argv[1]).read_text())['addons']
if not items or any(not isinstance(x.get('sha256'),str) or len(x['sha256'])!=64 for x in items):
    raise SystemExit('all addon output hashes must already be pinned; bootstrap mode is not permitted here')
PY

mkdir -p "$WORK/downloads" "$WORK/sources" "$OUTPUT"
export TZ=UTC LC_ALL=C.UTF-8 LANG=C.UTF-8 ZERO_AR_DATE=1
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1795910400}"
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]] || fail 'SOURCE_DATE_EPOCH must be an integer'
export PATH="$PREFIX/bin:$PATH"
export LD_LIBRARY_PATH="$PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export CC=clang CXX=clang++ npm_config_arch=arm64
export npm_config_nodedir="$PREFIX"
export npm_config_python="$(command -v python3)"
export npm_config_build_from_source=true
export NODE_OPTIONS="--require=$ROOT/runtime/platform-linux-quiet.cjs"
export CARGO_HOME="$WORK/cargo-home" CARGO_TARGET_DIR="$WORK/cargo-target"
mkdir -p "$CARGO_HOME" "$CARGO_TARGET_DIR"

log "Fetch npm CLI $NPM_CLI_VERSION and node-gyp $NODE_GYP_VERSION from the locked commit"
NPM_CLI="$WORK/npm-cli"
NPM_CLI_REPOSITORY="$(get_lock npm_cli repository)"
if [[ ! -d "$NPM_CLI/.git" ]]; then
  git clone --quiet --filter=blob:none --no-checkout "$NPM_CLI_REPOSITORY" "$NPM_CLI"
fi
git -C "$NPM_CLI" fetch --quiet --depth 1 origin "$NPM_CLI_COMMIT"
git -C "$NPM_CLI" checkout --quiet --detach FETCH_HEAD
git -C "$NPM_CLI" reset --hard "$NPM_CLI_COMMIT" >/dev/null
git -C "$NPM_CLI" clean -fdx >/dev/null
[[ "$(git -C "$NPM_CLI" rev-parse HEAD)" == "$NPM_CLI_COMMIT" ]] || fail 'npm CLI source commit mismatch'
(cd "$NPM_CLI" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund)
NPM_TAR_VERSION="$(node -p "require('$NPM_CLI/package-lock.json').packages['node_modules/tar'].version")"
[[ -f "$NPM_CLI/node_modules/tar/package.json" && "$(node -p "require('$NPM_CLI/node_modules/tar/package.json').version")" == "$NPM_TAR_VERSION" ]] || fail 'pinned npm CLI tar dependency is missing or mismatched'
NPM11="$NPM_CLI/bin/npm-cli.js"
NODE_GYP="$NPM_CLI/node_modules/node-gyp/bin/node-gyp.js"
[[ "$(node "$NPM11" --version)" == "$NPM_CLI_VERSION" ]] || fail "pinned npm CLI must be $NPM_CLI_VERSION"
[[ "$(node "$NODE_GYP" --version)" == "v$NODE_GYP_VERSION" ]] || fail "pinned node-gyp must be $NODE_GYP_VERSION"

python3 - "$ROOT" <<'PY' > "$WORK/addons.tsv"
import json,pathlib,sys
root=pathlib.Path(sys.argv[1])
lock=json.loads((root/'dependencies/upstream.lock.json').read_text())
locked={x['name']:x for x in lock['dependencies']}
addons=json.loads((root/'runtime/manifest/addons.json').read_text())['addons']
for addon in addons:
    if addon['source_type']=='project': continue
    item=locked[addon['source_ref']]
    if item['source_type']=='git':
        fields=[addon['name'],addon['source_ref'],addon['artifact'],addon['version'],'git',item['repository'],item['commit'],'','']
    else:
        fields=[addon['name'],addon['source_ref'],addon['artifact'],addon['version'],'npm','','',item['tarball'],item['integrity']]
    print('|'.join(fields))
PY

log 'Build the six upstream native addons for Termux/Bionic AArch64'
while IFS='|' read -r name ref artifact version source_type repository commit tarball integrity; do
  source="$WORK/sources/$ref"
  mkdir -p "$(dirname "$source")"
  if [[ "$source_type" == git ]]; then
    if [[ -d "$source" && ! -d "$source/.git" ]]; then rm -rf "$source"; fi
    if [[ ! -d "$source/.git" ]]; then
      git clone --quiet --filter=blob:none --no-checkout "$repository" "$source"
    fi
    git -C "$source" fetch --quiet --depth 1 origin "$commit"
    git -C "$source" checkout --quiet --detach FETCH_HEAD
    git -C "$source" reset --hard "$commit" >/dev/null
    git -C "$source" clean -fdx >/dev/null
    [[ "$(git -C "$source" rev-parse HEAD)" == "$commit" ]] || fail "$name source commit mismatch"
    if [[ -f "$source/.gitmodules" ]]; then
      git -C "$source" submodule sync --recursive
      git -C "$source" submodule update --init --recursive
      if git -C "$source" submodule status --recursive | grep -E '^[+-U]'; then fail "$name submodule identity mismatch"; fi
    fi
  else
    archive="$WORK/downloads/${name//\//_}.tgz"
    if [[ ! -f "$archive" ]]; then
      curl --fail --location --retry 3 --retry-all-errors "$tarball" --output "$archive"
    fi
    actual="sha512-$(openssl dgst -sha512 -binary "$archive" | base64 -w0)"
    [[ "$actual" == "$integrity" ]] || fail "$name npm SRI mismatch"
    rm -rf "$source"
    mkdir -p "$source"
    tar -xzf "$archive" --strip-components=1 -C "$source"
  fi
  python3 - "$source/package.json" "$name" "$version" <<'PY'
import json,sys
p=json.load(open(sys.argv[1],encoding='utf-8'))
if p.get('name')!=sys.argv[2] or p.get('version')!=sys.argv[3]:
    raise SystemExit(f"source identity mismatch: expected {sys.argv[2]}@{sys.argv[3]}, got {p.get('name')}@{p.get('version')}")
PY
  if [[ "$name" != '@vscode/native-watchdog' ]]; then
    api_version="$(get_lock node_addon_api "$name" version)"
    api_spec="$(get_lock node_addon_api "$name" package_spec)"
    api_tarball="$(get_lock node_addon_api "$name" tarball)"
    api_integrity="$(get_lock node_addon_api "$name" integrity)"
    declared="$(python3 - "$source/package.json" <<'PY'
import json,sys
p=json.load(open(sys.argv[1],encoding='utf-8'))
print(p.get('dependencies',{}).get('node-addon-api',p.get('devDependencies',{}).get('node-addon-api','')))
PY
)"
    [[ "$declared" == "$api_spec" ]] || fail "$name node-addon-api dependency mismatch"
    api_archive="$WORK/downloads/node-addon-api-${api_version}.tgz"
    if [[ ! -f "$api_archive" ]]; then
      curl --fail --location --retry 3 --retry-all-errors "$api_tarball" --output "$api_archive"
      actual="sha512-$(openssl dgst -sha512 -binary "$api_archive" | base64 -w0)"
      [[ "$actual" == "$api_integrity" ]] || fail "$name node-addon-api SRI mismatch"
    fi
    actual_api="sha512-$(openssl dgst -sha512 -binary "$api_archive" | base64 -w0)"
    [[ "$actual_api" == "$api_integrity" ]] || fail "$name cached node-addon-api SRI mismatch"
    api_dir="$source/node_modules/node-addon-api"
    rm -rf "$api_dir"
    mkdir -p "$api_dir"
    tar -xzf "$api_archive" --strip-components=1 -C "$api_dir"
    [[ "$(node -p "require('$api_dir/package.json').version")" == "$api_version" ]] || fail "$name node-addon-api version mismatch"
  fi
  python3 "$ROOT/ci/apply-addon-source-patch.py" --manifest "$MANIFEST" --addon "$name" --source-dir "$source" || fail "$name source patch failed"
  [[ -f "$source/binding.gyp" ]] || fail "$name source has no binding.gyp"
  gyp_args=(--nodedir="$PREFIX" --arch=arm64 --release)
  case "$name" in
    '@vscode/sqlite3') (cd "$source" && NODE_PATH="$NPM_CLI/node_modules" node "$NODE_GYP" rebuild "${gyp_args[@]}") ;;
    kerberos) (cd "$source" && node "$NODE_GYP" rebuild "${gyp_args[@]}" --kerberos_use_rtld=false) ;;
    *) (cd "$source" && node "$NODE_GYP" rebuild "${gyp_args[@]}") ;;
  esac
  filename="${artifact##*/}"
  built="$source/build/Release/$filename"
  [[ -f "$built" ]] || fail "$name did not produce $built"
  target="$OUTPUT/$artifact"
  mkdir -p "$(dirname "$target")"
  install -m 0755 "$built" "$target"
  printf 'ADDON_BUILT %s %s\n' "$name" "$(sha256sum "$target" | awk '{print $1}')"
done < "$WORK/addons.tsv"

log 'Build the project-owned vsda N-API addon'
VSDA_ROOT="$ROOT/native/vsda-rs"
cargo test --locked --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo build --locked --release --bin vsda-cli --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo check --locked --features napi --lib --manifest-path "$VSDA_ROOT/Cargo.toml"
cargo build --locked --release --features napi --lib --manifest-path "$VSDA_ROOT/Cargo.toml"
VSDA_ADDON="$CARGO_TARGET_DIR/release/vsda.node"
install -m 0755 "$CARGO_TARGET_DIR/release/libvsda.so" "$VSDA_ADDON"
install -D -m 0755 "$VSDA_ADDON" "$OUTPUT/node_modules/vsda/build/Release/vsda.node"
VSDA_CLI="$CARGO_TARGET_DIR/release/vsda-cli" node "$ROOT/tests/native/vsda-napi-smoke.cjs" "$OUTPUT/node_modules/vsda/build/Release/vsda.node"

log 'Verify ELF architecture, Bionic dependencies and exact pinned hashes'
PLATFORM_LIB_DIR="$(bionic_android_system_lib_dir "$PREFIX")" || fail 'Android platform library directory missing'
while IFS= read -r -d '' artifact; do
  readelf -h "$artifact" | grep -q 'Machine:.*AArch64' || fail "not an AArch64 ELF: $artifact"
  if readelf --version-info "$artifact" 2>/dev/null | grep -q 'GLIBC_'; then fail "glibc symbol version in $artifact"; fi
  needed="$(readelf -d "$artifact" | sed -n 's/.*Shared library: \[\(.*\)\].*/\1/p')"
  for library in $needed; do
    origin=''; status=0
    origin="$(bionic_library_origin "$library" "$PREFIX/lib" "$PLATFORM_LIB_DIR")" || status=$?
    [[ "$status" -eq 0 ]] || fail "$artifact requires unresolved Bionic library $library (status=$status)"
    printf 'ADDON_LIBRARY %s %s %s\n' "${artifact#"$OUTPUT"/}" "$origin" "$library"
  done
  printf 'ADDON_ELF_OK %s\n' "${artifact#"$OUTPUT"/}"
done < <(find "$OUTPUT" -type f -name '*.node' -print0)
addon_count="$(find "$OUTPUT" -type f -name '*.node' | wc -l | tr -d ' ')"
[[ "$addon_count" == 7 ]] || fail "expected exactly seven native addon outputs, found $addon_count"

python3 "$ROOT/ci/verify-addon-hashes.py" --manifest "$MANIFEST" --server-root "$OUTPUT" --mode candidate
python3 - "$MANIFEST" "$OUTPUT" "$WORK/addon-output-hashes.json" <<'PY'
import hashlib,json,pathlib,sys
manifest=json.loads(pathlib.Path(sys.argv[1]).read_text())
root=pathlib.Path(sys.argv[2]); output=pathlib.Path(sys.argv[3])
items=[]
for addon in manifest['addons']:
    path=root/addon['artifact']
    if not path.is_file(): raise SystemExit(f"missing built addon: {addon['name']}")
    actual=hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != addon['sha256']:
        raise SystemExit(f"hash mismatch {addon['name']}: expected {addon['sha256']} got {actual}")
    items.append({'name':addon['name'],'version':addon['version'],'artifact':addon['artifact'],'sha256':actual})
output.write_text(json.dumps({'schema_version':1,'addons':items},indent=2,sort_keys=True)+'\n')
print(f'ADDON_HASH_REPORT {output}')
PY
printf '\nPASS: seven Termux/Bionic native addons built and matched the pinned SHA-256 values.\n'
printf 'OUTPUT_DIR=%s\nHASH_REPORT=%s\n' "$OUTPUT" "$WORK/addon-output-hashes.json"
