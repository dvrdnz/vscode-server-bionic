#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
python3 "$ROOT/tools/validate_manifests.py"

SERVER_RELEASE_ARGS=()
if [[ -n "${SERVER_RELEASE_VERSION:-}" ]]; then
  SERVER_RELEASE_ARGS=(--version "$SERVER_RELEASE_VERSION")
fi
SERVER_RELEASE_METADATA="$(python3 "$ROOT/ci/server_release_catalog.py" \
  --catalog "$ROOT/runtime/manifest/server-releases.json" \
  "${SERVER_RELEASE_ARGS[@]}")" || fail 'cannot resolve default server release'
SERVER_RELEASES_METADATA="$(python3 "$ROOT/ci/server_release_catalog.py" \
  --catalog "$ROOT/runtime/manifest/server-releases.json" \
  --all-complete)" || fail 'cannot resolve complete server release set'
BUNDLE_VERSION="$(python3 "$ROOT/ci/server_release_catalog.py" \
  --catalog "$ROOT/runtime/manifest/server-releases.json" \
  --bundle-version)" || fail 'cannot resolve bundle package version'
mapfile -t SELECTED_RELEASE_FIELDS < <(printf '%s\n' "$SERVER_RELEASE_METADATA")
[[ "${#SELECTED_RELEASE_FIELDS[@]}" -eq 7 ]] || fail 'default server release metadata is incomplete'
SERVER_RELEASE_VERSION="${SELECTED_RELEASE_FIELDS[0]}"
DEFAULT_COMMIT="${SELECTED_RELEASE_FIELDS[1]}"
PATCHES_MANIFEST="$ROOT/${SELECTED_RELEASE_FIELDS[4]}"
NATIVE_ARTIFACTS_MANIFEST="$ROOT/${SELECTED_RELEASE_FIELDS[5]}"
EXTENSION_EXCLUSIONS_MANIFEST="$ROOT/${SELECTED_RELEASE_FIELDS[6]}"
NODE_VERSION="$(python3 - "$ROOT/runtime/manifest/runtime.json" <<'PY'
import json,sys
print(json.load(open(sys.argv[1]))['runtime']['version'])
PY
)"
VERSION="${PACKAGE_VERSION:-${BUNDLE_VERSION}-1}"
STAGE="${STAGE_ROOT:-}"
OUT="${OUT_DIR:-$ROOT/dist}"

mapfile -t SERVER_RELEASE_LINES < <(printf '%s\n' "$SERVER_RELEASES_METADATA")
[[ "${#SERVER_RELEASE_LINES[@]}" -gt 0 ]] || fail 'complete server release set is empty'
SERVER_COMMITS=()
SERVER_ROOTS=()
DEFAULT_FOUND=false
for line in "${SERVER_RELEASE_LINES[@]}"; do
  IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default <<< "$line"
  [[ "$release_archive_status" == verified ]] || fail "$release_version archive pin is not verified"
  SERVER_COMMITS+=("$release_commit")
  SERVER_ROOTS+=("$STAGE/lib/vscode-server-bionic/.vscode-server/bin/$release_commit")
  if [[ "$release_commit" == "$DEFAULT_COMMIT" ]]; then DEFAULT_FOUND=true; fi
done
[[ "$DEFAULT_FOUND" == true ]] || fail "selected default commit is not in the complete release catalog: $DEFAULT_COMMIT"
SERVER_COMMITS_TEXT="${SERVER_COMMITS[*]}"

mkdir -p "$OUT"
if find "$OUT" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
  fail "OUT_DIR must be empty before packaging to prevent stale artifact reuse: $OUT"
fi
[[ "$VERSION" =~ ^[0-9][A-Za-z0-9.+:~_-]*$ ]] || fail 'PACKAGE_VERSION must be set to a valid Debian version.'
[[ "$VERSION" == "$BUNDLE_VERSION"-* ]] || fail "PACKAGE_VERSION must start with the catalog bundle version $BUNDLE_VERSION-"
[[ -n "$STAGE" && -d "$STAGE" ]] || fail 'STAGE_ROOT must point to an assembled package root.'
command -v dpkg-deb >/dev/null 2>&1 || fail 'dpkg-deb is required in the build container.'
command -v sha256sum >/dev/null 2>&1 || fail 'sha256sum is required.'

PAYLOAD="$STAGE/lib/vscode-server-bionic"
[[ -x "$PAYLOAD/runtime/bin/node" ]] || fail 'Missing runtime/bin/node in staged payload.'
[[ -d "$PAYLOAD/.vscode-server/bin" ]] || fail 'Missing .vscode-server/bin multi-release payload root.'
[[ -f "$PAYLOAD/runtime/platform-linux-quiet.cjs" ]] || fail 'Missing Linux platform compatibility shim.'
[[ -f "$PAYLOAD/runtime/bionic-watcher-fallback.cjs" ]] || fail 'Missing Bionic watcher fallback shim.'

python3 - "$ROOT" "$PAYLOAD" "$SERVER_RELEASES_METADATA" "$SERVER_RELEASE_VERSION" "$ADDON_HASH_MODE" <<'PY'
import hashlib, json, os, pathlib, sys
root, payload = map(pathlib.Path, sys.argv[1:3])
release_rows, selected_version, mode = sys.argv[3:]

def sha(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda:f.read(1024*1024), b''): h.update(chunk)
    return h.hexdigest()

runtime_doc=json.loads((root/'runtime/manifest/runtime.json').read_text())
addons=json.loads((root/'runtime/manifest/addons.json').read_text())['addons']
if mode not in ('bootstrap','candidate','release'):
    raise SystemExit('ADDON_HASH_MODE must be bootstrap, candidate or release')
pending=[a for a in addons if a.get('sha256') is None]
rows=[]
for line in release_rows.splitlines():
    fields=line.split('\t')
    if len(fields)!=8: raise SystemExit(f'invalid server release catalog row: {line!r}')
    version,commit,archive_sha,archive_status,patches_rel,native_rel,exclusions_rel,is_default=fields
    if archive_status!='verified': raise SystemExit(f'{version} archive digest is not verified')
    server=payload/'.vscode-server'/'bin'/commit
    if not server.is_dir(): raise SystemExit(f'missing server payload for {version}/{commit}: {server}')
    product=json.loads((server/'product.json').read_text())
    if product.get('version')!=version or product.get('commit')!=commit:
        raise SystemExit(f'server identity mismatch at {server}: expected {version}/{commit}, got {product.get("version")!r}/{product.get("commit")!r}')
    server_package=json.loads((server/'package.json').read_text())
    native_build=server_package.get('nativeBuild')
    expected_node_target=runtime_doc['runtime']['version']
    if not isinstance(native_build,dict) or native_build.get('runtime')!='node' or native_build.get('target')!=expected_node_target:
        raise SystemExit(f'{version} server nativeBuild target is incompatible with shared Node {expected_node_target}: {native_build!r}')
    expected_node_link=os.path.relpath(payload/'runtime/bin/node',server)
    node=server/'node'
    if not node.is_symlink() or os.readlink(node)!=expected_node_link or node.resolve()!= (payload/'runtime/bin/node').resolve():
        raise SystemExit(f'{version} server/node must point to the one shared runtime: {expected_node_link}')
    for addon in addons:
        rel=pathlib.PurePosixPath(addon['artifact'])
        if rel.is_absolute() or '..' in rel.parts: raise SystemExit(f'unsafe addon path: {addon["artifact"]}')
        shared=payload/'shared-addons'/pathlib.Path(*rel.parts)
        installed=server/pathlib.Path(*rel.parts)
        if not shared.is_file() or shared.is_symlink(): raise SystemExit(f'missing shared addon build: {shared}')
        if not installed.is_file() or installed.is_symlink(): raise SystemExit(f'missing server addon copy: {installed}')
        shared_hash=sha(shared)
        if sha(installed)!=shared_hash: raise SystemExit(f'{version} addon copy differs from shared build: {addon["name"]}')
        expected_hash=addon.get('sha256')
        if expected_hash is None:
            print(f'BOOTSTRAP_HASH_PENDING {version} {addon["name"]} {shared_hash}')
        elif shared_hash!=expected_hash:
            raise SystemExit(f'Addon SHA-256 mismatch: {addon["name"]}: expected {expected_hash}, got {shared_hash}')
    native=json.loads((root/native_rel).read_text())
    rows.append((version,commit,patches_rel,native_rel,exclusions_rel,native.get('release_ready')))

if selected_version not in {row[0] for row in rows}:
    raise SystemExit(f'default server release {selected_version} is absent from staged payload')
readiness=[row[5] for row in rows]
if any(value not in (True,False) for value in readiness):
    raise SystemExit('every native-artifact manifest must declare boolean release_ready')
if mode=='bootstrap' and (len(pending)!=len(addons) or any(readiness)):
    raise SystemExit('bootstrap packaging requires all addon hashes pending and every release gate closed')
if mode=='candidate' and (pending or all(readiness)):
    raise SystemExit('candidate packaging requires all addon hashes pinned and at least one release gate closed')
if mode=='release' and (pending or not all(readiness)):
    raise SystemExit('release packaging requires all addon hashes pinned and every release gate open')

runtime=runtime_doc['runtime']
shim=runtime_doc['platform_shim']
shim_path=payload/shim['artifact']
if not shim_path.is_file() or sha(shim_path)!=shim['sha256']:
    raise SystemExit('Platform shim missing or SHA-256 mismatch')
for helper in runtime_doc.get('additional_shims',[]):
    helper_path=payload/'runtime'/pathlib.Path(helper['artifact']).name
    if not helper_path.is_file() or sha(helper_path)!=helper['sha256']:
        raise SystemExit(f'Runtime helper missing or SHA-256 mismatch: {helper["name"]}')
node=payload/'runtime/bin/node'
if sha(node)!=runtime['sha256']:
    raise SystemExit(f'Node SHA-256 mismatch: expected {runtime["sha256"]}, got {sha(node)}')
for library in runtime_doc['bundled_libraries']:
    path=payload/'runtime/lib'/library['name']
    if not path.is_file() or sha(path)!=library['sha256']:
        raise SystemExit(f'Runtime library missing or SHA-256 mismatch: {library["name"]}')
control_template=(root/'packaging/termux/control.in').read_text()
control_depends=next((line.split(':',1)[1].strip() for line in control_template.splitlines() if line.startswith('Depends:')), '')
expected_depends=', '.join(runtime_doc['external_termux_dependencies'])
if control_depends!=expected_depends:
    raise SystemExit(f'Package Depends mismatch: expected {expected_depends!r}, got {control_depends!r}')
print(f'Validated {len(rows)} server trees, one shared runtime and {len(addons)} shared native addon builds.')
PY

# Validate each commit-specific patch chain against its own untransformed server tree
# before the packaging-only extension signature transformation is applied.
while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
  server_root="$PAYLOAD/.vscode-server/bin/$release_commit"
  python3 "$ROOT/tools/apply_patches.py" \
    --server-root "$server_root" \
    --manifest "$ROOT/$release_patches" \
    --patch-dir "$ROOT/dependencies/patches" \
    --repo-root "$ROOT" \
    --verify-final

done <<< "$SERVER_RELEASES_METADATA"

# Apply the signature compatibility transformation independently to every server
# payload. Exact patch-chain hashes have already been checked above.
while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
  server_root="$PAYLOAD/.vscode-server/bin/$release_commit"
  python3 "$ROOT/ci/bionic-extension-signatures.py" "$server_root" --apply
  python3 "$ROOT/ci/bionic-extension-signatures.py" "$server_root" --remove-package
  python3 "$ROOT/ci/bionic-extension-signatures.py" "$server_root" --verify
  python3 "$ROOT/ci/bionic-extension-exclusions.py" \
    "$server_root" \
    --manifest "$ROOT/$release_exclusions" \
    --release-version "$release_version" \
    --verify
  python3 "$ROOT/ci/native-artifact-policy.py" \
    "$server_root" \
    --policy "$ROOT/$release_native" \
    --release-version "$release_version" \
    --replacement-root "$PAYLOAD" \
    --exclusions-manifest "$ROOT/$release_exclusions" \
    --verify-final

done <<< "$SERVER_RELEASES_METADATA"
bash "$ROOT/ci/check-bionic-elf.sh" "$PAYLOAD"
python3 "$ROOT/ci/audit-icu-symbols.py" "$PAYLOAD"

PKGROOT="$(mktemp -d "${TMPDIR:-/tmp}/vscode-bionic-deb.XXXXXXXX")"
trap 'rm -rf "$PKGROOT"' EXIT
TERMUX_PACKAGE_PREFIX="$PKGROOT/data/data/com.termux/files/usr"
INSTALLROOT="$TERMUX_PACKAGE_PREFIX/lib/vscode-server-bionic"
SERVER_BIN_ROOT="$INSTALLROOT/.vscode-server/bin"
install -d "$PKGROOT/DEBIAN" "$TERMUX_PACKAGE_PREFIX/bin" "$INSTALLROOT/runtime" "$SERVER_BIN_ROOT"
cp -a "$PAYLOAD/runtime/." "$INSTALLROOT/runtime/"
cp -a "$PAYLOAD/.vscode-server/bin/." "$SERVER_BIN_ROOT/"
while IFS=$'\t' read -r release_version release_commit release_archive_sha release_archive_status release_patches release_native release_exclusions release_default; do
  server_root="$SERVER_BIN_ROOT/$release_commit"
  [[ -d "$server_root" ]] || fail "package staging is missing server tree $release_version/$release_commit"
  rm -f "$server_root/node"
  install -m 0755 "$ROOT/packaging/termux/server-node" "$server_root/node"
done <<< "$SERVER_RELEASES_METADATA"
sed -e "s/@SERVER_COMMIT@/$DEFAULT_COMMIT/g" -e "s/@SERVER_COMMITS@/$SERVER_COMMITS_TEXT/g" "$ROOT/packaging/termux/code-server-bionic" > "$TERMUX_PACKAGE_PREFIX/bin/code-server-bionic"
chmod 0755 "$TERMUX_PACKAGE_PREFIX/bin/code-server-bionic"
sed -e "s/@SERVER_COMMIT@/$DEFAULT_COMMIT/g" -e "s/@SERVER_COMMITS@/$SERVER_COMMITS_TEXT/g" -e "s/@NODE_VERSION@/$NODE_VERSION/g" "$ROOT/packaging/termux/postinst" > "$PKGROOT/DEBIAN/postinst"
chmod 0755 "$PKGROOT/DEBIAN/postinst"
for script in prerm postrm; do install -m 0755 "$ROOT/packaging/termux/$script" "$PKGROOT/DEBIAN/$script"; done

build_package() {
  local version="$1" target="$2"
  sed "s/@VERSION@/$version/" "$ROOT/packaging/termux/control.in" > "$PKGROOT/DEBIAN/control"
  if grep -E '@(VERSION|SERVER_COMMIT|SERVER_COMMITS|NODE_VERSION)@' \
    "$TERMUX_PACKAGE_PREFIX/bin/code-server-bionic" "$PKGROOT/DEBIAN/postinst" "$PKGROOT/DEBIAN/control" >/dev/null; then
    fail 'Unsubstituted package metadata placeholder remains.'
  fi
  chmod 0755 "$PKGROOT/DEBIAN"
  find "$PKGROOT" -type d -exec chmod 0755 {} +
  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"
  find "$PKGROOT" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
  bash "$ROOT/ci/check-bionic-elf.sh" "$PKGROOT"
  dpkg-deb --root-owner-group --uniform-compression -Zxz --threads-max=1 --build "$PKGROOT" "$target"
  dpkg-deb --info "$target"
  dpkg-deb --contents "$target" >/dev/null
  bash "$ROOT/tools/check-termux-deb-prefix.sh" "$target"
  (cd "$(dirname "$target")" && sha256sum "$(basename "$target")" > "$(basename "$target").sha256")
}

PACKAGE="$OUT/vscode-server-bionic_${VERSION}_aarch64.deb"
build_package "$VERSION" "$PACKAGE"
printf 'PACKAGE=%s\n' "$PACKAGE"
if [[ -n "${UPGRADE_TEST_VERSION:-}" ]]; then
  UPGRADE_DIR="$OUT/upgrade-test"
  mkdir -p "$UPGRADE_DIR"
  UPGRADE_PACKAGE="$UPGRADE_DIR/vscode-server-bionic_${UPGRADE_TEST_VERSION}_aarch64.deb"
  build_package "$UPGRADE_TEST_VERSION" "$UPGRADE_PACKAGE"
  printf 'UPGRADE_TEST_PACKAGE=%s\n' "$UPGRADE_PACKAGE"
fi
