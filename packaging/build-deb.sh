#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
python3 "$ROOT/tools/validate_manifests.py"
readarray -t SERVER_ID < <(python3 - "$ROOT/runtime/manifest/patches.json" <<'PY'
import json,sys
patches=json.load(open(sys.argv[1]))['patches']
commits={p['target_commit'] for p in patches}
versions={p['target_version'] for p in patches}
if len(commits)!=1 or len(versions)!=1: raise SystemExit('patch manifest must pin one server commit and version')
print(next(iter(versions)))
print(next(iter(commits)))
PY
)
SERVER_VERSION="${SERVER_ID[0]}"
COMMIT="${SERVER_ID[1]}"
NODE_VERSION="$(python3 - "$ROOT/runtime/manifest/runtime.json" <<'PY'
import json,sys
print(json.load(open(sys.argv[1]))['runtime']['version'])
PY
)"
VERSION="${PACKAGE_VERSION:-${SERVER_VERSION}-1}"
STAGE="${STAGE_ROOT:-}"
OUT="${OUT_DIR:-$ROOT/dist}"

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
mkdir -p "$OUT"
if find "$OUT" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
  fail "OUT_DIR must be empty before packaging to prevent stale artifact reuse: $OUT"
fi
[[ "$VERSION" =~ ^[0-9][A-Za-z0-9.+:~_-]*$ ]] || fail 'PACKAGE_VERSION must be set to a valid Debian version.'
[[ "$VERSION" == "$SERVER_VERSION"-* ]] || fail "PACKAGE_VERSION must start with the pinned VS Code version $SERVER_VERSION-"
[[ -n "$STAGE" && -d "$STAGE" ]] || fail 'STAGE_ROOT must point to an assembled package root.'
command -v dpkg-deb >/dev/null 2>&1 || fail 'dpkg-deb is required in the build container.'
command -v sha256sum >/dev/null 2>&1 || fail 'sha256sum is required.'


PAYLOAD="$STAGE/lib/vscode-server-bionic"
[[ -x "$PAYLOAD/runtime/bin/node" ]] || fail 'Missing runtime/bin/node in staged payload.'
[[ -f "$PAYLOAD/server/out/server-main.js" ]] || fail 'Missing server/out/server-main.js in staged payload.'
[[ -f "$PAYLOAD/server/product.json" ]] || fail 'Missing server/product.json; cannot verify server identity.'
[[ -L "$PAYLOAD/server/node" && "$(readlink "$PAYLOAD/server/node")" == "../runtime/bin/node" ]] || fail 'Staged server/node must point to the bundled Bionic Node runtime.'
[[ -f "$PAYLOAD/runtime/platform-linux-quiet.cjs" ]] || fail 'Missing Linux platform compatibility shim.'
[[ -f "$PAYLOAD/runtime/bionic-watcher-fallback.cjs" ]] || fail 'Missing Bionic watcher fallback shim.'

python3 - "$ROOT" "$PAYLOAD" <<'PY'
import hashlib, json, os, pathlib, sys
root, payload = map(pathlib.Path, sys.argv[1:])

def sha(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda:f.read(1024*1024), b''): h.update(chunk)
    return h.hexdigest()

runtime_doc=json.loads((root/'runtime/manifest/runtime.json').read_text())
addons=json.loads((root/'runtime/manifest/addons.json').read_text())['addons']
mode=os.environ.get("ADDON_HASH_MODE", "release")
if mode not in ("bootstrap", "release"): raise SystemExit("ADDON_HASH_MODE must be bootstrap or release")
pending=[a for a in addons if a.get("sha256") is None]
native_policy=json.loads((root/'runtime/manifest/native-artifacts.json').read_text())
if mode == "bootstrap":
    if len(pending) != len(addons) or any(a.get("status") != "output-hash-pending-first-CI-build" for a in pending):
        raise SystemExit("bootstrap requires every addon hash to be explicitly pending")
    if native_policy.get('release_ready') is not False:
        raise SystemExit("bootstrap packaging requires release_ready=false")
elif pending:
    raise SystemExit("release packaging requires all addon output hashes to be pinned")
elif native_policy.get('release_ready') is not True:
    raise SystemExit("release packaging requires native-artifact manifest release_ready=true")
runtime=runtime_doc['runtime']
shim=runtime_doc['platform_shim']
shim_path=payload/shim['artifact']
if not shim_path.is_file() or sha(shim_path) != shim['sha256']:
    raise SystemExit('Platform shim missing or SHA-256 mismatch')
for helper in runtime_doc.get('additional_shims', []):
    helper_path=payload/'runtime'/pathlib.Path(helper['artifact']).name
    if not helper_path.is_file() or sha(helper_path) != helper['sha256']:
        raise SystemExit(f"Runtime helper missing or SHA-256 mismatch: {helper['name']}")
node=payload/'runtime/bin/node'
actual=sha(node)
if actual != runtime['sha256']:
    raise SystemExit(f'Node SHA-256 mismatch: expected {runtime["sha256"]}, got {actual}')

for library in runtime_doc['bundled_libraries']:
    path=payload/'runtime/lib'/library['name']
    if not path.is_file(): raise SystemExit(f'Missing bundled runtime library: {path}')
    actual=sha(path)
    if actual != library['sha256']:
        raise SystemExit(f'Runtime library SHA-256 mismatch: {library["name"]}: expected {library["sha256"]}, got {actual}')

server=payload/'server'
for addon in addons:
    path=server/addon["artifact"]
    if not path.is_file(): raise SystemExit("Missing addon: {}: {}".format(addon["name"],path))
    actual=sha(path)
    expected_hash=addon.get("sha256")
    if expected_hash is None:
        print("BOOTSTRAP_HASH_PENDING {} {}".format(addon["name"],actual))
    elif actual != expected_hash:
        raise SystemExit("Addon SHA-256 mismatch: {}: expected {}, got {}".format(addon["name"],expected_hash,actual))
control_template=(root/'packaging/termux/control.in').read_text()
control_depends=next((line.split(':',1)[1].strip() for line in control_template.splitlines() if line.startswith('Depends:')), '')
expected_depends=', '.join(json.loads((root/'runtime/manifest/runtime.json').read_text())['external_termux_dependencies'])
if control_depends != expected_depends:
    raise SystemExit(f'Package Depends mismatch: expected {expected_depends!r}, got {control_depends!r}')

product=json.loads((server/'product.json').read_text())
patches_doc=json.loads((root/'runtime/manifest/patches.json').read_text())['patches']
expected_commits={p['target_commit'] for p in patches_doc}
expected_versions={p['target_version'] for p in patches_doc}
if len(expected_commits)!=1 or len(expected_versions)!=1:
    raise SystemExit('patch manifest must pin exactly one server commit and version')
expected_commit=next(iter(expected_commits))
expected_version=next(iter(expected_versions))
if product.get('commit') != expected_commit or product.get('version') != expected_version:
    raise SystemExit(f'VS Code Server identity mismatch: expected {expected_version}/{expected_commit}, got {product.get("version")!r}/{product.get("commit")!r}')
print('Staged runtime, {} native module files, addon hashes and server identity verified.'.format(len(addons)))
PY

# A target may have several ordered patches. Verify the final result hash once
# per target, while the patch tool validates descriptor hashes and chain links.
python3 "$ROOT/tools/apply_patches.py" \
  --server-root "$PAYLOAD/server" \
  --manifest "$ROOT/runtime/manifest/patches.json" \
  --patch-dir "$ROOT/dependencies/patches" \
  --repo-root "$ROOT" \
  --verify-final

# Packaging is a public entrypoint too: do not trust a caller-provided stage to
# have passed the assembly pipeline's Model 3 and final ELF checks. Exact
# final patch-chain hashes were checked above, so only now alter server-main.js.
python3 "$ROOT/ci/bionic-extension-signatures.py" "$PAYLOAD/server" --apply
python3 "$ROOT/ci/bionic-extension-signatures.py" "$PAYLOAD/server" --remove-package
python3 "$ROOT/ci/bionic-extension-signatures.py" "$PAYLOAD/server" --verify
python3 "$ROOT/ci/bionic-extension-exclusions.py" \
  "$PAYLOAD/server" \
  --manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" \
  --verify
python3 "$ROOT/ci/native-artifact-policy.py" \
  "$PAYLOAD/server" \
  --policy "$ROOT/runtime/manifest/native-artifacts.json" \
  --replacement-root "$PAYLOAD" \
  --exclusions-manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json" \
  --verify-final
bash "$ROOT/ci/check-bionic-elf.sh" "$PAYLOAD"
python3 "$ROOT/ci/audit-icu-symbols.py" "$PAYLOAD"

PKGROOT="$(mktemp -d "${TMPDIR:-/tmp}/vscode-bionic-deb.XXXXXXXX")"
trap 'rm -rf "$PKGROOT"' EXIT
TERMUX_PACKAGE_PREFIX="$PKGROOT/data/data/com.termux/files/usr"
INSTALLROOT="$TERMUX_PACKAGE_PREFIX/lib/vscode-server-bionic"
SERVERROOT="$INSTALLROOT/.vscode-server/bin/$COMMIT"
install -d "$PKGROOT/DEBIAN" "$TERMUX_PACKAGE_PREFIX/bin" "$INSTALLROOT/runtime" "$INSTALLROOT/.vscode-server/bin"
cp -a "$PAYLOAD/runtime/." "$INSTALLROOT/runtime/"
install -d "$SERVERROOT"
cp -a "$PAYLOAD/server/." "$SERVERROOT/"
rm -f "$SERVERROOT/node"
install -m 0755 "$ROOT/packaging/termux/server-node" "$SERVERROOT/node"
sed -e "s/@SERVER_COMMIT@/$COMMIT/g" "$ROOT/packaging/termux/code-server-bionic" > "$TERMUX_PACKAGE_PREFIX/bin/code-server-bionic"
chmod 0755 "$TERMUX_PACKAGE_PREFIX/bin/code-server-bionic"
sed -e "s/@SERVER_COMMIT@/$COMMIT/g" -e "s/@NODE_VERSION@/$NODE_VERSION/g" "$ROOT/packaging/termux/postinst" > "$PKGROOT/DEBIAN/postinst"
chmod 0755 "$PKGROOT/DEBIAN/postinst"
for script in prerm postrm; do install -m 0755 "$ROOT/packaging/termux/$script" "$PKGROOT/DEBIAN/$script"; done
# build_package <version> <target .deb>
# Writes the control file with the given version, normalizes the timestamps
# for reproducibility and builds the package. The package root already holds
# the transformed server tree, so a second call only changes the version.
build_package() {
  local version="$1" target="$2"
  sed "s/@VERSION@/$version/" "$ROOT/packaging/termux/control.in" > "$PKGROOT/DEBIAN/control"
  if grep -E '@(VERSION|SERVER_COMMIT|NODE_VERSION)@' "$TERMUX_PACKAGE_PREFIX/bin/code-server-bionic" "$PKGROOT/DEBIAN/postinst" "$PKGROOT/DEBIAN/control" >/dev/null; then fail 'Unsubstituted package metadata placeholder remains.'; fi
  chmod 0755 "$PKGROOT/DEBIAN"
  find "$PKGROOT" -type d -exec chmod 0755 {} +
  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"
  find "$PKGROOT" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
  bash "$ROOT/ci/check-bionic-elf.sh" "$PKGROOT"
  # dpkg-deb selects the compression type with -Z<type>. It has no
  # --compression long option, so a long form aborts the build with
  # "unknown option --compression=xz".
  dpkg-deb --root-owner-group --uniform-compression -Zxz --threads-max=1 --build "$PKGROOT" "$target"
  dpkg-deb --info "$target"
  dpkg-deb --contents "$target" >/dev/null
  bash "$ROOT/tools/check-termux-deb-prefix.sh" "$target"
  (cd "$(dirname "$target")" && sha256sum "$(basename "$target")" > "$(basename "$target").sha256")
}

PACKAGE="$OUT/vscode-server-bionic_${VERSION}_aarch64.deb"
build_package "$VERSION" "$PACKAGE"
printf 'PACKAGE=%s\n' "$PACKAGE"

# The device test of the upgrade and rollback gate needs a second installable
# package with a different version. The staged server tree was transformed in
# place above, so the second package is built from the same package root
# instead of running the whole packaging stage a second time.
if [[ -n "${UPGRADE_TEST_VERSION:-}" ]]; then
  UPGRADE_DIR="$OUT/upgrade-test"
  mkdir -p "$UPGRADE_DIR"
  UPGRADE_PACKAGE="$UPGRADE_DIR/vscode-server-bionic_${UPGRADE_TEST_VERSION}_aarch64.deb"
  build_package "$UPGRADE_TEST_VERSION" "$UPGRADE_PACKAGE"
  printf 'UPGRADE_TEST_PACKAGE=%s\n' "$UPGRADE_PACKAGE"
fi
