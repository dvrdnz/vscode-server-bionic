# Build process

## Release policy

The release artifact is a prebuilt Termux AArch64 `.deb`. The target device must
not compile Rust/C++ or download build dependencies during installation. The
package installs under `$PREFIX` and does not modify `$HOME/.vscode-server`.

## Build entrypoint

The full build is `ci/assemble-termux-runtime.sh`. It is designed to run only
inside the pinned `termux/termux-docker:aarch64` image on an AArch64 GitHub
runner. Before creating build directories or invoking the Termux package
manager, it requires a Docker/Podman marker and an exact `TERMUX_IMAGE` value
matching the image digest in `ci/toolchain.lock.json`. Direct execution on the
Termux host is rejected. The clean container bootstrap does not provide
`python3`, so the image/digest and Android Rust-std package pin needed for the
preflight are read from the lock file by a strict Bash-only parser. The
container identity and build-path guards run before `pkg update`; only after
those checks does the assembly install Python and the remaining build tools.
Python's installed version is then checked against the lock file. The
`.github/workflows/ci.yml` workflow runs metadata/static gates and then this
build.

The complete lock-file byte sequence is SHA-256-pinned in
`ci/toolchain-lock.sh` and verified before the image guard or package-manager
activity. Updating `ci/toolchain.lock.json` therefore requires an intentional,
reviewed update of that digest and its regression test. `TMPDIR` is resolved
through symlinks and must remain at or below `$PREFIX/tmp`; it is validated
before `mkdir -p` creates it. Both independent Docker invocations explicitly
pass the pinned `TERMUX_IMAGE` value into the container.

The assembly stages are:

1. Install and version-check the Termux toolchain: Node 24.22.3, bootstrap
   npm 12.2.3, npm CLI 11.20.0 pinned by Git commit, its lockfile-pinned
   node-gyp 12.4.0, Clang 21.1.8, Rust 1.100.0, the separately pinned
   `rust-std-aarch64-linux-android` package 1.100.0-1, Python 3.14.10,
   CMake 4.5.1 and GNU Make 4.4.1. The Android target `std`, `core` and `alloc`
   `.rlib` files are checked before compilation. The MIT krb5 package
   (`krb5` 1.22.3) is installed at its pinned version as well: it supplies
   the `gssapi/gssapi.h` headers and runtime libraries for the kerberos
   build. The addon is linked against the Termux-provided SONAMEs; its
   transitive `libcom_err.so.3` dependency is resolved by the Termux loader.
2. Download the Node 24.22.3 and ICU 79.1 Termux packages and verify their
   package SHA-256 values from `runtime/manifest/runtime.json`.
3. Download the official VS Code Server 1.148.0 Linux AArch64 archive for the
   commit in `runtime/manifest/patches.json`; extract safely and verify both
   version and commit in `product.json` before touching server files.
4. Apply both exact-byte server-main patches. Each patch checks descriptor
   hash, upstream source hash, replacement occurrence count and resulting file
   hash. A base mismatch aborts; no fuzzy patching is permitted. Then patch the
   compiled extension-signature service to return its documented not-executed
   result before loading `@vscode/vsce-sign`, and set the
   `extensions.verifySignature` schema default to `false`. The transform fails
   closed unless both exact compiled modules match the expected upstream call
   structure.
5. Exclude the GitHub Copilot extension and apply the exact native ELF policy.
   The policy removes the `vsce-sign` ELF; only after that succeeds does the
   assembly remove the whole package and verify it is absent. Bootstrap mode
   permits a non-release payload only if every ELF has a resolved disposition.
6. Fetch the six upstream addon sources from full Git commit pins or the
   npm tarball with its SHA-512 SRI. For Git dependencies, initialize and verify
   all recursively pinned submodules before compilation (including spdlog's
   vendored header dependency). Verify each source package and the matching
   package in the server archive. Fetch only the exact, SRI-pinned
   `node-addon-api` headers needed by each build; runtime JS dependencies remain
   those from the official server archive. Compile against the pinned Termux
   Node headers using the pinned node-gyp source lock. The kerberos addon is
   built in link mode (`--kerberos_use_rtld=false`), so the linker records the
   SONAMEs of the MIT krb5 libraries it actually uses. The upstream package
   would otherwise load `libcom_err.so.2` by name, which Termux does not ship:
   MIT krb5 1.22.3 provides `libcom_err.so.3`.
7. Run Rust tests and build the project `vsda` Node-API addon using the
   committed `Cargo.lock` and `--locked`; run its WASM interop tests. The Rust
   compiler and Android target standard-library package are version-checked
   independently to prevent mixed toolchain installations.
8. Stage Node, ICU libraries, the Linux-platform compatibility shim, the
   official server tree and all seven native modules. Remove any glibc/musl
   optional `@parcel/watcher` prebuild packages so its pinned loader falls back
   to the locally built Bionic `build/Release/watcher.node`. Remove the
   upstream glibc copy of the kerberos addon that the official archive keeps
   under `build/Release/obj.target/`, reject a kerberos build that carries
   glibc symbol versions, and require every dynamic dependency of the kerberos
   addon to be resolvable from the Termux prefix. Run module
   load/functional smoke tests and inspect ELF architecture, interpreter and
   dynamic dependencies for glibc requirements.
9. Select addon hash mode automatically from the manifest. When all seven output
   hashes are explicitly pending, apply and verify the resolved ELF policy in
   bootstrap mode while keeping `release_ready=false`, then build a non-release
   `+bootstrap` package and
   emit `addon-output-hashes.json` with the hashes of the actual staged `.node`
   files. Once all seven hashes have been reviewed and committed to the manifest,
   the same entrypoint selects release mode and refuses any pending or
   mismatched hash. A mixed pinned/pending manifest is rejected.
10. Recheck runtime, addon, patch and server identity data, build the `.deb`,
   install it in the Termux container, verify the bundled Node/platform shim,
   and remove it. A sentinel confirms that `$HOME/.vscode-server` is unchanged.
11. Repeat the complete build in a second clean container. Require the two
    `.deb` files, build provenance and addon-output hash reports to be
    byte-for-byte identical, then upload the package, checksums, provenance and
    bootstrap hash report.

## Reproducibility and release gates

The source versions, Node/ICU package hashes and header-package SRI values are
pinned. Addon output hashes are learned only from the actual Bionic build
artifacts during the first bootstrap build; they are not guessed from upstream
source or device-probe files. The `+bootstrap` package is a diagnostic build
artifact, not a release. The signature policy is part of the build provenance;
no extension-signature or publisher-certificate requirement is imposed in the
Bionic profile. Promote its seven hashes into
`runtime/manifest/addons.json`, review the diff, and rerun the pipeline in
release mode before considering a release.

The Termux container is pinned by digest; compiler and package-manager versions
are checked. The official server archive is commit-pinned and its whole-archive
SHA-256 is pinned in `ci/toolchain.lock.json`; the build verifies that digest
before safe extraction, then verifies `product.json` and both patched-file
hashes. The build intentionally fails if a pinned package is unavailable or a
source/binary hash differs. Do not silently refresh hashes to make a failed
build pass.

A successful single CI build proves that the workflow produced a package; it
does not alone prove bit-for-bit reproducibility. Reproducibility requires two
independent builds from the same commit with matching `.deb` hashes. Device
installation, update/removal behavior and a real Remote-SSH connection remain
separate release gates.

The patch descriptors declare `base_provenance: verified_upstream`. The build
verifies the exact source SHA-256 values against the downloaded official server
archive before applying either patch; any mismatch stops the build.
