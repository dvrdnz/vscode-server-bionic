#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
ASSEMBLY="$ROOT/ci/assemble-termux-runtime.sh"
PACKAGING="$ROOT/packaging/build-deb.sh"
WORKFLOW="$ROOT/.github/workflows/ci.yml"

# The packaging stage transforms the staged server tree in place, so it must
# run exactly once per stage. A second invocation would compare the already
# transformed server-main.js against the patch chain hash and abort the build.
count="$(grep -cF 'bash "$ROOT/packaging/build-deb.sh"' "$ASSEMBLY")"
[[ "$count" -eq 1 ]] || { echo "ERROR: expected exactly one packaging invocation, found $count" >&2; exit 1; }
grep -Fq 'git -C "$source" submodule update --init --recursive' "$ASSEMBLY" || {
  echo 'ERROR: pinned upstream submodules are not initialized' >&2; exit 1;
}
grep -Fq 'RUST_VERSION="$(get_toolchain build_tools rustc)"' "$ASSEMBLY" || {
  echo 'ERROR: Rust compiler version is not read from the pinned toolchain lock' >&2; exit 1;
}
grep -Fq 'rust-std-aarch64-linux-android=$RUST_STD_ANDROID_VERSION' "$ASSEMBLY" || {
  echo 'ERROR: Android Rust standard library is not installed at its locked version' >&2; exit 1;
}
grep -Fq 'rust_std_aarch64_linux_android' "$ROOT/ci/toolchain.lock.json" || {
  echo 'ERROR: Android Rust standard library version is not pinned' >&2; exit 1;
}
grep -Fq 'dpkg-query -W -f='"'"'${Version}'"'"' rust-std-aarch64-linux-android' "$ASSEMBLY" || {
  echo 'ERROR: Android Rust standard library package version is not checked' >&2; exit 1;
}
grep -Fq 'vscode_bionic_require_termux_container "$TERMUX_IMAGE_REF"' "$ASSEMBLY" || {
  echo 'ERROR: assembly does not enforce the pinned container guard' >&2; exit 1;
}
grep -Fq 'source "$ROOT/ci/source-provenance.sh"' "$ASSEMBLY" || {
  echo 'ERROR: assembly does not use the verified source-provenance resolver' >&2; exit 1;
}
grep -Fq 'SOURCE_COMMIT="$(vscode_bionic_resolve_source_commit "$ROOT")"' "$ASSEMBLY" || {
  echo 'ERROR: assembly does not resolve source identity before building' >&2; exit 1;
}
# The pinned container entrypoint starts every command through "env -i" with a
# fixed allow-list, so a Docker environment variable never reaches the build.
# Every build input therefore travels as a positional argument and is
# re-exported by the login shell before the assembly starts.
for build_input in 'TERMUX_IMAGE="$1"' 'SOURCE_DATE_EPOCH="$2"' 'BIONIC_SOURCE_COMMIT="$3"' 'BIONIC_SOURCE_WORKTREE_CLEAN="$4"'; do
  [[ "$(grep -Fc "$build_input" "$WORKFLOW")" -eq 2 ]] || {
    echo "ERROR: both independent container builds must restore $build_input from an explicit positional argument" >&2; exit 1;
  }
done
[[ "$(grep -Fc 'export TERMUX_IMAGE SOURCE_DATE_EPOCH BIONIC_SOURCE_COMMIT BIONIC_SOURCE_WORKTREE_CLEAN' "$WORKFLOW")" -eq 2 ]] || {
  echo 'ERROR: the container build programs must export every build input to the assembly' >&2; exit 1;
}
[[ "$(grep -Fc "' _ \"\$TERMUX_IMAGE\" \"\$SOURCE_DATE_EPOCH\" \"\$SOURCE_COMMIT\" true" "$WORKFLOW")" -eq 2 ]] || {
  echo 'ERROR: both container builds must pass every build input to the login shell as an argument' >&2; exit 1;
}
for build_input in TERMUX_IMAGE SOURCE_DATE_EPOCH BIONIC_SOURCE_COMMIT BIONIC_SOURCE_WORKTREE_CLEAN; do
  if grep -Fq -- "--env $build_input=" "$WORKFLOW"; then
    echo "ERROR: $build_input must not be passed as a Docker environment variable; the container entrypoint discards it" >&2; exit 1
  fi
done
[[ "$(grep -Fc 'bash /workspace/ci/assemble-termux-runtime.sh' "$WORKFLOW")" -eq 2 ]] || {
  echo 'ERROR: both builds must execute the read-only mounted source tree directly' >&2; exit 1;
}
if grep -Fq 'cp -a /workspace/.' "$WORKFLOW"; then
  echo 'ERROR: workflow still copies the Git checkout into the Termux container' >&2; exit 1
fi
grep -Fq 'git status --porcelain --untracked-files=all' "$WORKFLOW" || {
  echo 'ERROR: GitHub runner does not reject a dirty source worktree before Docker' >&2; exit 1;
}
guard_line="$(grep -nF 'vscode_bionic_require_termux_container "$TERMUX_IMAGE_REF"' "$ASSEMBLY" | cut -d: -f1)"
pkg_update_line="$(grep -nF 'apt-get update' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
[[ -n "$guard_line" && -n "$pkg_update_line" && "$guard_line" -lt "$pkg_update_line" ]] || {
  echo 'ERROR: container guard must run before the package index update' >&2; exit 1;
}
pkg_install_line="$(grep -nF 'apt-get install -y "nodejs-lts=$preflight_node"' "$ASSEMBLY" | cut -d: -f1)"
python_need_line="$(grep -nF 'need python3' "$ASSEMBLY" | cut -d: -f1)"
first_python_lock_read_line="$(grep -nF '="$(get_toolchain ' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
lock_parser_line="$(grep -nF 'source "$ROOT/ci/toolchain-lock.sh"' "$ASSEMBLY" | cut -d: -f1)"
rust_std_lock_line="$(grep -nF 'RUST_STD_ANDROID_VERSION="$(vscode_bionic_get_rust_std_version "$TOOLCHAIN_LOCK")"' "$ASSEMBLY" | cut -d: -f1)"
image_lock_line="$(grep -nF 'TERMUX_IMAGE_REF="$(vscode_bionic_get_termux_image_ref "$TOOLCHAIN_LOCK")"' "$ASSEMBLY" | cut -d: -f1)"
[[ -n "$pkg_install_line" && -n "$python_need_line" && "$pkg_install_line" -lt "$python_need_line" ]] || {
  echo 'ERROR: python3 must be installed before it is required' >&2; exit 1;
}
[[ -n "$first_python_lock_read_line" && "$pkg_install_line" -lt "$first_python_lock_read_line" ]] || {
  echo 'ERROR: Python-backed lock reads must start only after Python installation' >&2; exit 1;
}
[[ -n "$lock_parser_line" && "$lock_parser_line" -lt "$guard_line" ]] || {
  echo 'ERROR: shell-only lock parser must be loaded before container identity validation' >&2; exit 1;
}
[[ -n "$rust_std_lock_line" && "$rust_std_lock_line" -lt "$guard_line" ]] || {
  echo 'ERROR: early Rust std pin must be read without Python before container validation' >&2; exit 1;
}
[[ -n "$image_lock_line" && "$image_lock_line" -lt "$guard_line" ]] || {
  echo 'ERROR: exact image/digest must be read without Python before container validation' >&2; exit 1;
}
grep -Fq 'python3 tests/ci/check-native-artifact-policy.py' "$WORKFLOW" || {
  echo 'ERROR: native artifact manifest checker is not executed by CI' >&2; exit 1;
}
grep -Fq -- '--verify-final' "$ASSEMBLY" || {
  echo 'ERROR: assembly does not verify the final server ELF inventory' >&2; exit 1;
}
grep -Fq 'check-bionic-elf.sh' "$ASSEMBLY" || {
  echo 'ERROR: assembly does not audit every final ELF for Bionic ABI compatibility' >&2; exit 1;
}
grep -Fq 'check-bionic-elf.sh' "$PACKAGING" || {
  echo 'ERROR: direct packaging does not audit every final ELF for Bionic ABI compatibility' >&2; exit 1;
}
grep -Fq 'bash tests/ci/check-bionic-elf.sh' "$WORKFLOW" || {
  echo 'ERROR: Bionic ELF audit regression test is not executed by CI' >&2; exit 1;
}
grep -Fq -- '--verify-final' "$PACKAGING" || {
  echo 'ERROR: standalone packaging does not verify the final server ELF inventory' >&2; exit 1;
}
grep -Fq 'cargo test --locked --manifest-path "$VSDA_ROOT/Cargo.toml"' "$ASSEMBLY" || {
  echo 'ERROR: Rust unit tests are not part of the assembly build' >&2; exit 1;
}
grep -Fq 'node --check tests/native/vsda-napi-smoke.cjs' "$WORKFLOW" || {
  echo 'ERROR: committed N-API smoke test syntax is not checked by CI' >&2; exit 1;
}
grep -Fq '/native/vsda-re/' "$ROOT/.gitignore" || {
  echo 'ERROR: local vsda research data is not protected from accidental Git inclusion' >&2; exit 1;
}
grep -Fq 'tests/native/vsda-napi-smoke.cjs' "$ASSEMBLY" || {
  echo 'ERROR: assembly still depends on non-committed vsda research artifacts' >&2; exit 1;
}
if grep -Fq 'native/vsda-re/' "$ASSEMBLY"; then
  echo 'ERROR: CI assembly references ignored local reverse-engineering material' >&2; exit 1;
fi
grep -Fq 'ci/toolchain-lock.sh' "$WORKFLOW" || {
  echo 'ERROR: shell-only toolchain lock parser is not covered by CI syntax checks' >&2; exit 1;
}
grep -Fq 'bash tests/ci/check-toolchain-bootstrap.sh' "$WORKFLOW" || {
  echo 'ERROR: Python-free bootstrap regression test is not executed by CI' >&2; exit 1;
}
grep -Fq 'ADDON_HASH_MODE="${ADDON_HASH_MODE:-auto}"' "$ASSEMBLY" || {
  echo 'ERROR: addon hash mode does not auto-select bootstrap/release' >&2; exit 1;
}
grep -Fq 'source Git worktree must be clean' "$ROOT/ci/source-provenance.sh" || {
  echo 'ERROR: build provenance can claim a commit while the source worktree is dirty' >&2; exit 1;
}
grep -Fq 'source_worktree_clean=true' "$ASSEMBLY" || {
  echo 'ERROR: build provenance does not record clean source state' >&2; exit 1;
}
grep -Fq 'SOURCE_DATE_EPOCH must be a non-negative Unix timestamp' "$ASSEMBLY" || {
  echo 'ERROR: deterministic build timestamp is not validated' >&2; exit 1;
}
grep -Fq 'SOURCE_DATE_EPOCH must be supplied together with the verified source commit' "$ASSEMBLY" || {
  echo 'ERROR: a build input that never reached the container does not stop the build' >&2; exit 1;
}
grep -Fq 'bash tests/ci/check-container-env-forwarding.sh' "$WORKFLOW" || {
  echo 'ERROR: the container environment forwarding regression test is not executed by CI' >&2; exit 1;
}
grep -Fq 'OUT_DIR must be empty before a build' "$ASSEMBLY" || {
  echo 'ERROR: assembly can reuse stale output artifacts' >&2; exit 1;
}
grep -Fq 'OUT_DIR must be empty before packaging' "$PACKAGING" || {
  echo 'ERROR: standalone packaging can reuse stale output artifacts' >&2; exit 1;
}
grep -Fq 'if [ -z "${KRB5_CONFIG:-}" ] && [ -f "$PREFIX/etc/krb5.conf" ]; then' "$ROOT/packaging/termux/server-node" || {
  echo 'ERROR: Node wrapper must not force a missing Kerberos configuration file' >&2; exit 1;
}
grep -Fq 'VSCODE_AGENT_FOLDER="$ROOT/.vscode-server"' "$ROOT/packaging/termux/server-node" || {
  echo 'ERROR: package Node wrapper does not isolate the server data folder' >&2; exit 1;
}
grep -Fq 'process.env.VSCODE_AGENT_FOLDER' "$ROOT/packaging/termux/postinst" || {
  echo 'ERROR: package postinst does not verify the isolated server data folder' >&2; exit 1;
}
grep -Fq 'PACKAGE_DATA_SENTINEL=' "$ASSEMBLY" || {
  echo 'ERROR: package removal test does not preserve data under the package-owned server folder' >&2; exit 1;
}
grep -Fq 'dpkg removal deleted user data under the package-owned VSCODE_AGENT_FOLDER' "$ASSEMBLY" || {
  echo 'ERROR: package removal test does not assert preservation of package-owned server data' >&2; exit 1;
}
grep -Fq 'process.env.VSCODE_AGENT_FOLDER' "$ASSEMBLY" || {
  echo 'ERROR: package install test does not verify VSCODE_AGENT_FOLDER isolation' >&2; exit 1;
}
grep -Fq 'HOME_SERVER_DIR="$HOME/.vscode-server"' "$ASSEMBLY" || {
  echo 'ERROR: user-state preservation sentinel is not initialized' >&2; exit 1;
}
grep -Fq "server=payload/'server'" "$PACKAGING" || {
  echo 'ERROR: packaging validator does not bind the staged server root' >&2; exit 1;
}
grep -Fq 'addon-output-hashes.json' "$ASSEMBLY" || {
  echo 'ERROR: bootstrap addon hashes are not emitted' >&2; exit 1;
}
grep -Fq 'cmp --silent "$first_dir/addon-output-hashes.json"' "$WORKFLOW" || {
  echo 'ERROR: independent builds do not compare addon hash reports' >&2; exit 1;
}
grep -Fq 'release/addon-output-hashes.json' "$WORKFLOW" || {
  echo 'ERROR: addon hash report is not uploaded with the package' >&2; exit 1;
}
if grep -Fq 'ALLOW_UNPINNED_ADDON_SHA256' "$ASSEMBLY" "$PACKAGING"; then
  echo 'ERROR: legacy unpinned-addon bypass remains' >&2
  exit 1
fi
verify_lock_line="$(grep -nF 'vscode_bionic_verify_toolchain_lock "$TOOLCHAIN_LOCK"' "$ASSEMBLY" | cut -d: -f1)"
path_guard_line="$(grep -nF 'vscode_bionic_guard_paths "$ROOT" "$TERMUX_SYSTEM_PREFIX" "$TMPDIR"' "$ASSEMBLY" | cut -d: -f1)"
tmpdir_create_line="$(grep -nF 'mkdir -p "$TMPDIR"' "$ASSEMBLY" | cut -d: -f1)"
[[ -n "$verify_lock_line" && "$verify_lock_line" -lt "$guard_line" && "$verify_lock_line" -lt "$pkg_update_line" ]] || { echo 'ERROR: full lock integrity check must precede container and package operations' >&2; exit 1; }
[[ -n "$path_guard_line" && -n "$tmpdir_create_line" && "$path_guard_line" -lt "$tmpdir_create_line" && "$tmpdir_create_line" -lt "$pkg_update_line" ]] || { echo 'ERROR: TMPDIR must be validated before it is created or package operations begin' >&2; exit 1; }
image_arg_count="$(grep -Fc -- "' _ \"\$TERMUX_IMAGE\" \"\$SOURCE_DATE_EPOCH\" \"\$SOURCE_COMMIT\" true" "$WORKFLOW")"
image_restore_count="$(grep -Fc -- 'TERMUX_IMAGE="$1"' "$WORKFLOW")"
[[ "$image_arg_count" -eq 2 && "$image_restore_count" -eq 2 ]] || {
  echo "ERROR: both Docker login shells must restore every build input from the explicit positional arguments (args=$image_arg_count restores=$image_restore_count)" >&2
  exit 1
}
extract_line="$(grep -nF 'python3 "$ROOT/ci/extract-server.py"' "$ASSEMBLY" | cut -d: -f1)"
patch_line="$(grep -nF "log 'Apply exact-byte VS Code patches'" "$ASSEMBLY" | cut -d: -f1)"
patch_copy_line="$(grep -nF 'cp -a "$PATCH_STAGING/." "$PAYLOAD/server/"' "$ASSEMBLY" | cut -d: -f1)"
extension_exclusion_line="$(grep -nF 'python3 "$ROOT/ci/bionic-extension-exclusions.py"' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
policy_apply_line="$(grep -nF 'python3 "$ROOT/ci/native-artifact-policy.py"' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
addons_line="$(grep -nF "log 'Build the upstream native addons'" "$ASSEMBLY" | cut -d: -f1)"
patch_chain_verify_line="$(grep -nF 'tools/apply_patches.py' "$PACKAGING" | cut -d: -f1)"
signature_disable_line="$(grep -nF 'bionic-extension-signatures.py" "$PAYLOAD/server" --apply' "$PACKAGING" | cut -d: -f1)"
vsce_package_remove_line="$(grep -nF 'bionic-extension-signatures.py" "$PAYLOAD/server" --remove-package' "$PACKAGING" | cut -d: -f1)"
signature_verify_line="$(grep -nF 'bionic-extension-signatures.py" "$PAYLOAD/server" --verify' "$PACKAGING" | cut -d: -f1)"
final_policy_line="$(grep -nF 'python3 "$ROOT/ci/native-artifact-policy.py"' "$PACKAGING" | tail -n1 | cut -d: -f1)"
elf_audit_line="$(grep -nF 'check-bionic-elf.sh' "$PACKAGING" | head -n1 | cut -d: -f1)"
package_root_elf_audit_line="$(grep -nF 'check-bionic-elf.sh" "$PKGROOT"' "$PACKAGING" | cut -d: -f1)"
dpkg_build_line="$(grep -nF -- '--build "$PKGROOT" "$target"' "$PACKAGING" | cut -d: -f1)"
[[ -n "$extract_line" && -n "$patch_line" && -n "$patch_copy_line" && -n "$extension_exclusion_line" && -n "$policy_apply_line" && -n "$addons_line" && "$extract_line" -lt "$patch_line" && "$patch_line" -lt "$patch_copy_line" && "$patch_copy_line" -lt "$extension_exclusion_line" && "$extension_exclusion_line" -lt "$policy_apply_line" && "$policy_apply_line" -lt "$addons_line" ]] || {
  echo 'ERROR: assembly order must be extraction, exact patches, exclusion, ELF policy, then native addon builds' >&2; exit 1;
}
[[ -n "$patch_chain_verify_line" && -n "$signature_disable_line" && -n "$vsce_package_remove_line" && -n "$signature_verify_line" && -n "$final_policy_line" && -n "$elf_audit_line" && -n "$package_root_elf_audit_line" && -n "$dpkg_build_line" && "$patch_chain_verify_line" -lt "$signature_disable_line" && "$signature_disable_line" -lt "$vsce_package_remove_line" && "$vsce_package_remove_line" -lt "$signature_verify_line" && "$signature_verify_line" -lt "$final_policy_line" && "$final_policy_line" -lt "$elf_audit_line" && "$elf_audit_line" -lt "$package_root_elf_audit_line" && "$package_root_elf_audit_line" -lt "$dpkg_build_line" ]] || {
  echo 'ERROR: packaging must verify each patch chain final hash before signature transformation, then verify final policies/ELFs before dpkg-deb' >&2; exit 1;
}
# The upgrade and rollback test package must be built from the same package
# root. Running the whole packaging stage a second time would compare the
# already transformed server-main.js against the patch chain hash.
build_package_calls="$(grep -cF 'build_package "' "$PACKAGING")"
[[ "$build_package_calls" -eq 2 ]] || {
  echo "ERROR: the packaging stage must build the candidate and the upgrade-test package from one package root, found $build_package_calls calls" >&2
  exit 1
}
if grep -Fq 'python3 "$ROOT/ci/bionic-extension-signatures.py"' "$ASSEMBLY"; then
  echo 'ERROR: signature transform must not alter server-main.js before the patch descriptor hash check' >&2; exit 1;
fi
grep -Fq -- '--apply --bootstrap' "$ASSEMBLY" || { echo 'ERROR: native artifact policy does not run in explicit bootstrap mode' >&2; exit 1; }
grep -Fq 'BOOTSTRAP_SUFFIX=~bootstrap' "$ASSEMBLY" || { echo 'ERROR: bootstrap package version must sort before the eventual release' >&2; exit 1; }
grep -Fq 'UPGRADE_TEST_VERSION="${SERVER_VERSION}-1~bootstrap2"' "$ASSEMBLY" || {
  echo 'ERROR: the upgrade and rollback test package is not requested with a second bootstrap version' >&2; exit 1;
}
grep -Fq 'UPGRADE_TEST_VERSION' "$PACKAGING" || {
  echo 'ERROR: the packaging stage does not build the upgrade and rollback test package' >&2; exit 1;
}
grep -Fq 'UPGRADE_DIR="$OUT/upgrade-test"' "$PACKAGING" || {
  echo 'ERROR: the upgrade and rollback test package must not replace the installable candidate' >&2; exit 1;
}
grep -Fq 'release/upgrade-test/*.deb' "$WORKFLOW" || {
  echo 'ERROR: the upgrade and rollback test package is not uploaded with the candidate' >&2; exit 1;
}
grep -Fq 'cmp --silent "${first_upgrade[0]}" "${second_upgrade[0]}"' "$WORKFLOW" || {
  echo 'ERROR: independent builds do not compare the upgrade and rollback test package' >&2; exit 1;
}
if command -v dpkg >/dev/null 2>&1; then
  dpkg --compare-versions '1.148.0-1~bootstrap' lt '1.148.0-1~bootstrap2' || { echo 'ERROR: the upgrade test package does not sort above the candidate' >&2; exit 1; }
  dpkg --compare-versions '1.148.0-1~bootstrap2' lt '1.148.0-1' || { echo 'ERROR: the upgrade test package blocks a normal release upgrade' >&2; exit 1; }
fi
if command -v dpkg >/dev/null 2>&1; then
  dpkg --compare-versions '1.148.0-1~bootstrap' lt '1.148.0-1' || { echo 'ERROR: bootstrap package version blocks a normal release upgrade' >&2; exit 1; }
fi
grep -Fq -- '--exclusions-manifest "$ROOT/runtime/manifest/bionic-extension-exclusions.json"' "$ASSEMBLY" || { echo 'ERROR: native artifact policy is not bound to the reviewed extension exclusion manifest' >&2; exit 1; }
grep -Fq 'runtime/manifest/bionic-extension-exclusions.json' "$ASSEMBLY" || { echo 'ERROR: assembly does not consume the Bionic extension exclusion manifest' >&2; exit 1; }
grep -Fq 'verified_prior_patch:server-main-node-options' "$ROOT/dependencies/patches/bionic-disable-agent-host.patch.json" || { echo 'ERROR: chained Agent Host patch provenance is not tied to its preceding patch' >&2; exit 1; }
grep -Fq 'verified_prior_patch:bionic-disable-agent-host' "$ROOT/dependencies/patches/bionic-disable-copilot-sandbox-certificate-commands.patch.json" || { echo 'ERROR: chained Copilot command patch provenance is not tied to its preceding patch' >&2; exit 1; }
verify_exclusion_count="$(grep -Ec '^[[:space:]]+--verify$' "$ASSEMBLY")"
[[ "$verify_exclusion_count" -ge 2 ]] || { echo 'ERROR: extension absence is not verified immediately after pruning and before packaging' >&2; exit 1; }
grep -Fq 'bionic_extension_exclusions_sha256=' "$ASSEMBLY" || { echo 'ERROR: build provenance omits the extension exclusion manifest hash' >&2; exit 1; }
if grep -Fq 'COPILOT_TGREP_X64=' "$ASSEMBLY"; then
  echo 'ERROR: legacy one-off x64 tgrep removal remains alongside the policy' >&2; exit 1;
fi
grep -Fq -- '--kerberos_use_rtld=false' "$ASSEMBLY" || {
  echo 'ERROR: kerberos addon is not built in link mode' >&2; exit 1;
}
grep -Fq 'KERBEROS_NEEDED' "$ASSEMBLY" || {
  echo 'ERROR: kerberos dynamic dependencies are not verified against the Termux prefix' >&2; exit 1;
}
grep -Fq 'source "$ROOT/ci/addon-library-policy.sh"' "$ASSEMBLY" || {
  echo 'ERROR: the native addon library resolution policy is not bound to the assembly' >&2; exit 1;
}
grep -Fq 'bionic_library_origin' "$ASSEMBLY" || {
  echo 'ERROR: kerberos dynamic dependencies are not classified against the Termux prefix and the Android platform' >&2; exit 1;
}
grep -Fq 'ANDROID_SYSTEM_LIB_DIR' "$ASSEMBLY" || {
  echo 'ERROR: the Android platform library directory is not part of the dependency check' >&2; exit 1;
}
if grep -Fq 'requires a library the Termux prefix does not provide' "$ASSEMBLY"; then
  echo 'ERROR: the prefix-only dependency rule remains and rejects Android platform libraries' >&2; exit 1;
fi
grep -Fq 'bash tests/ci/check-addon-library-policy.sh' "$WORKFLOW" || {
  echo 'ERROR: the addon library resolution regression test is not executed by CI' >&2; exit 1;
}
grep -Fq 'ci/apply-addon-source-patch.py' "$ASSEMBLY" || {
  echo 'ERROR: the manifest-pinned addon source patch is not applied by the assembly' >&2; exit 1;
}
grep -Fq -- '--source-dir "$source"' "$ASSEMBLY" || {
  echo 'ERROR: the addon source patch is not applied to the fetched addon source tree' >&2; exit 1;
}
grep -Fq 'kerberos-android-unix-sources' "$ROOT/runtime/manifest/addons.json" || {
  echo 'ERROR: the addon manifest does not declare the kerberos Android source patch' >&2; exit 1;
}
grep -Fq 'kerberos addon does not link the Termux GSS library' "$ASSEMBLY" || {
  echo 'ERROR: the kerberos addon is not required to link the Termux GSS library' >&2; exit 1;
}
grep -Fq 'ci/apply-addon-source-patch.py' "$WORKFLOW" || {
  echo 'ERROR: the addon source patch tool is not covered by the CI Python syntax check' >&2; exit 1;
}
grep -Fq 'tests/test_addon_source_patch.py' "$WORKFLOW" || {
  echo 'ERROR: the addon source patch regression test is not covered by the CI Python syntax check' >&2; exit 1;
}
[[ -f "$ROOT/tests/fixtures/kerberos-2.1.1-binding.gyp" ]] || {
  echo 'ERROR: the pinned upstream kerberos binding.gyp fixture is missing' >&2; exit 1;
}
grep -Fq 'bash tests/packaging/check-dpkg-deb-options.sh' "$WORKFLOW" || {
  echo 'ERROR: the dpkg-deb option regression test is not executed by CI' >&2; exit 1;
}
grep -Fq 'ci/verify-addon-hashes.py' "$ASSEMBLY" || {
  echo 'ERROR: the built native addons are not verified against the pinned manifest hashes' >&2; exit 1;
}
grep -Fq -- '--mode "$ADDON_HASH_MODE"' "$ASSEMBLY" || {
  echo 'ERROR: the native addon hash verification is not bound to the resolved hash mode' >&2; exit 1;
}
# The upstream archive ships a prebuilt glibc vsda.node that the Rust build
# replaces. The hash comparison must therefore run after that build, or it
# would compare the wrong file.
addon_hash_verify_line="$(grep -nF 'python3 "$ROOT/ci/verify-addon-hashes.py"' "$ASSEMBLY" | cut -d: -f1)"
vsda_build_line="$(grep -nF "log 'Build Rust vsda N-API adapter'" "$ASSEMBLY" | cut -d: -f1)"
[[ -n "$addon_hash_verify_line" && -n "$vsda_build_line" && "$vsda_build_line" -lt "$addon_hash_verify_line" ]] || {
  echo 'ERROR: the addon hash verification must run after the Rust build that replaces the upstream vsda module' >&2; exit 1;
}
grep -Fq 'ci/verify-addon-hashes.py' "$WORKFLOW" || {
  echo 'ERROR: the native addon hash verification is not covered by the CI Python syntax check' >&2; exit 1;
}
if grep -v '^[[:space:]]*#' "$ROOT/packaging/build-deb.sh" | grep -Fq -- '--compression=xz'; then
  echo 'ERROR: dpkg-deb has no --compression long option; the compression type is selected with -Z' >&2; exit 1;
fi
grep -Fq -- '-Zxz' "$ROOT/packaging/build-deb.sh" || {
  echo 'ERROR: the package is not built with xz compression' >&2; exit 1;
}
grep -Fq 'bash -n "$script" || exit 1' "$WORKFLOW" || {
  echo 'ERROR: the shell syntax check parses only the first script instead of every script' >&2; exit 1;
}
grep -Fq 'for script in packaging/termux/code-server-bionic packaging/termux/server-node packaging/termux/postinst packaging/termux/prerm packaging/termux/postrm; do' "$WORKFLOW" || {
  echo 'ERROR: the maintainer script syntax check parses only the first script instead of every script' >&2; exit 1;
}
grep -Fq 'REMOVED_UPSTREAM_GLIBC_ARTIFACT' "$ASSEMBLY" || {
  echo 'ERROR: upstream glibc kerberos copy is not removed from the payload' >&2; exit 1;
}
grep -Fq 'fs.readdir' "$ROOT/runtime/bionic-watcher-fallback.cjs" || {
  echo 'ERROR: watcher ENOSPC fallback does not recursively poll the filesystem' >&2; exit 1;
}
if grep -Eq 'fs[.]watch[[:space:]]*[(]' "$ROOT/runtime/bionic-watcher-fallback.cjs"; then
  echo 'ERROR: watcher fallback must not allocate inotify watches' >&2; exit 1;
fi
grep -Fq 'bionic-watcher-fallback.cjs' "$ROOT/packaging/termux/server-node" || {
  echo 'ERROR: package Node wrapper does not load the ENOSPC watcher fallback' >&2; exit 1;
}
grep -Fq 'bionic-watcher-fallback.test.cjs' "$WORKFLOW" || {
  echo 'ERROR: watcher ENOSPC fallback regression test is not executed by CI' >&2; exit 1;
}
grep -Fq 'ci/audit-icu-symbols.py' "$WORKFLOW" || {
  echo 'ERROR: ICU diagnostic script is not covered by CI Python syntax checks' >&2; exit 1;
}
grep -Fq 'audit-icu-symbols.py' "$ASSEMBLY" || {
  echo 'ERROR: assembly does not report legacy ICU symbol references' >&2; exit 1;
}
grep -Fq 'icu_symbol_report_sha256' "$ASSEMBLY" || {
  echo 'ERROR: build provenance does not pin the ICU diagnostic report' >&2; exit 1;
}
grep -Fq 'icu-symbol-report.txt' "$WORKFLOW" || {
  echo 'ERROR: CI does not publish the ICU diagnostic report' >&2; exit 1;
}
grep -Fq 'audit-icu-symbols.py' "$PACKAGING" || {
  echo 'ERROR: standalone packaging does not report legacy ICU symbol references' >&2; exit 1;
}
grep -Fq 'getconf=$GETCONF_VERSION' "$ASSEMBLY" || {
  echo 'ERROR: build does not install the exact locked getconf package version' >&2; exit 1;
}
grep -Fq 'getconf' "$ROOT/ci/toolchain.lock.json" || {
  echo 'ERROR: getconf version is not pinned in the toolchain lock' >&2; exit 1;
}
grep -Fq 'getconf LONG_BIT' "$ASSEMBLY" || {
  echo 'ERROR: assembly does not verify 64-bit Remote-SSH getconf behavior' >&2; exit 1;
}
grep -Fq 'getconf LONG_BIT' "$ROOT/packaging/termux/postinst" || {
  echo 'ERROR: package postinst does not validate getconf for Remote-SSH bootstrap' >&2; exit 1;
}
grep -Eq '^Depends: .*getconf([, ]|$)' "$ROOT/packaging/termux/control.in" || {
  echo 'ERROR: package does not depend on the Termux getconf utility' >&2; exit 1;
}
grep -Fq 'libgssapi_krb5.so.2' "$ASSEMBLY" || {
  echo 'ERROR: Termux krb5 runtime libraries are not verified before packaging' >&2; exit 1;
}
grep -Fq "serverRequire('kerberos')" "$ROOT/ci/smoke-addons.cjs" || {
  echo 'ERROR: kerberos is not covered by the addon smoke test' >&2; exit 1;
}
grep -Fq '"kerberos"' "$ROOT/dependencies/upstream.lock.json" || {
  echo 'ERROR: kerberos source is not pinned in the upstream lock' >&2; exit 1;
}
grep -Fq '"kerberos"' "$ROOT/ci/toolchain.lock.json" || {
  echo 'ERROR: kerberos node-addon-api version is not pinned in the toolchain lock' >&2; exit 1;
}
grep -Fq '"krb5"' "$ROOT/ci/toolchain.lock.json" || {
  echo 'ERROR: Termux krb5 package version is not pinned in the toolchain lock' >&2; exit 1;
}
grep -Fq '"krb5"' "$ROOT/runtime/manifest/runtime.json" || {
  echo 'ERROR: krb5 is not declared as an external Termux dependency' >&2; exit 1;
}
grep -Fq 'krb5' "$ROOT/packaging/termux/control.in" || {
  echo 'ERROR: package does not depend on the Termux krb5 package' >&2; exit 1;
}
grep -Fq 'KRB5_CONFIG' "$ROOT/packaging/termux/server-node" || {
  echo 'ERROR: the server launcher does not point MIT krb5 at the Termux configuration' >&2; exit 1;
}
grep -Fq 'require_termux_published krb5' "$ASSEMBLY" || {
  echo 'ERROR: pinned Termux package versions are not checked before installation' >&2; exit 1;
}
grep -Fq 'require_termux_published rust-std-aarch64-linux-android' "$ASSEMBLY" || {
  echo 'ERROR: the pinned Android Rust standard library is not checked for availability' >&2; exit 1;
}
grep -Fq 'is not published in the pinned repository' "$ASSEMBLY" || {
  echo 'ERROR: a stale package pin does not report the published versions' >&2; exit 1;
}
if grep -Fq 'require_termux_candidate' "$ASSEMBLY"; then
  echo 'ERROR: the build still demands the repository candidate instead of a published pin' >&2; exit 1;
fi
grep -Fq "awk -F'|' '{ version=\$2; gsub" "$ASSEMBLY" || {
  echo 'ERROR: the availability check does not read the version from the padded madison field' >&2; exit 1;
}
grep -Fq 'vscode_bionic_get_termux_repository "$TOOLCHAIN_LOCK"' "$ASSEMBLY" || {
  echo 'ERROR: the build does not read the pinned Termux repository from the toolchain lock' >&2; exit 1;
}
grep -Fq 'apt-get update' "$ASSEMBLY" || {
  echo 'ERROR: the build does not update the package index from the pinned repository' >&2; exit 1;
}
grep -Fq 'apt-get install -y' "$ASSEMBLY" || {
  echo 'ERROR: the build does not install the build dependencies from the pinned repository' >&2; exit 1;
}
# Every pinned Termux package has to be requested at its pinned version.
# Without the version constraint apt installs the repository candidate, and the
# toolchain version check then fails on a version the lock never pinned.
grep -Fq '"nodejs-lts=$preflight_node"' "$ASSEMBLY" || {
  echo 'ERROR: the pinned nodejs-lts version is not requested at the installation' >&2; exit 1;
}
grep -Fq '"libicu=$preflight_icu"' "$ASSEMBLY" || {
  echo 'ERROR: the pinned libicu version is not requested at the installation' >&2; exit 1;
}
grep -Fq '"npm=$preflight_npm"' "$ASSEMBLY" || {
  echo 'ERROR: the pinned npm version is not requested at the installation' >&2; exit 1;
}
grep -Fq '"krb5=$preflight_krb5"' "$ASSEMBLY" || {
  echo 'ERROR: the pinned krb5 version is not requested at the installation' >&2; exit 1;
}
if grep -Eq '^[[:space:]]*pkg[[:space:]]+(update|install)' "$ASSEMBLY"; then
  echo 'ERROR: the build uses the Termux package wrapper, which replaces the repository with a random mirror' >&2; exit 1
fi
grep -Fq 'termux_repository' "$ROOT/ci/toolchain.lock.json" || {
  echo 'ERROR: the toolchain lock does not pin the Termux repository' >&2; exit 1;
}
if grep -Fq "awk -F'[|[:space:]]+'" "$ASSEMBLY"; then
  echo 'ERROR: the availability check still reads the version from a fixed field index' >&2; exit 1
fi
grep -Fq 'vscode_bionic_lock_get_string "$TOOLCHAIN_LOCK" termux_packages nodejs-lts' "$ASSEMBLY" || {
  echo 'ERROR: the pinned Node package version is not read with the shell-only lock reader' >&2; exit 1;
}
grep -Fq '[[ "$key" =~ ^[a-zA-Z0-9_-]+$ ]]' "$ROOT/ci/toolchain-lock.sh" || {
  echo 'ERROR: the early lock reader rejects hyphenated Termux package names' >&2; exit 1;
}
grep -Fq 'tool_banner_version' "$ASSEMBLY" || {
  echo 'ERROR: the toolchain version banner is not parsed' >&2; exit 1;
}
grep -Fq 'dpkg-query -W -f='"'"'${Version}'"'"' clang' "$ASSEMBLY" || {
  echo 'ERROR: the installed clang package version is not verified' >&2; exit 1;
}
if grep -Fq 'clang --version | awk' "$ASSEMBLY"; then
  echo 'ERROR: the clang version is still read from a fixed banner field' >&2; exit 1;
fi

# No tracked path may contain whitespace or a colon. Such names break shell
# quoting and are easy to create accidentally, for example by writing an
# editor buffer to a file named after a Git status heading.
while IFS= read -r tracked_path; do
  case "$tracked_path" in
    *[[:space:]]*|*:*)
      echo "ERROR: the repository contains a path with whitespace or a colon: $tracked_path" >&2
      exit 1
      ;;
  esac
done < <(git ls-files)
preflight_line="$(grep -nF 'require_termux_published nodejs-lts' "$ASSEMBLY" | cut -d: -f1)"
pkg_update_line="$(grep -nF 'apt-get update' "$ASSEMBLY" | head -n1 | cut -d: -f1)"
pkg_install_line="$(grep -nF 'apt-get install -y "nodejs-lts=$preflight_node"' "$ASSEMBLY" | cut -d: -f1)"
[[ -n "$preflight_line" && -n "$pkg_update_line" && -n "$pkg_install_line" ]] &&
  [[ "$pkg_update_line" -lt "$preflight_line" && "$preflight_line" -lt "$pkg_install_line" ]] || {
  echo 'ERROR: the package pin preflight must run after the index update and before the installation' >&2; exit 1;
}
printf '%s\n' 'PASS: submodule, Rust std pin, container guard, getconf, watcher fallback, bootstrap/release, packaging, sentinel, hash-report, signature-policy, package-pin preflight and kerberos runtime-loading contracts'
