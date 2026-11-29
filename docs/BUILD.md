# Build process

## Release policy

The release artifact is a prebuilt Termux AArch64 `.deb`. The target device must
not compile Rust/C++ or download build dependencies during installation. The
package installs under `$PREFIX` and does not modify `$HOME/.vscode-server`.

## Build entrypoint

The full build is `ci/assemble-termux-runtime.sh`. It is designed to run inside
the pinned `termux/termux-docker:aarch64` image on an AArch64 GitHub runner.
`.github/workflows/ci.yml` runs metadata/static gates and then this build.

The assembly stages are:

1. Install and version-check the Termux toolchain (Node 24.22.3, bootstrap
   npm 12.2.3, npm CLI 11.20.0 pinned by Git commit, its lockfile-pinned
   node-gyp 12.4.0, Clang 21.1.8, Rust 1.95.0, Python 3.14.6, CMake 4.4.4
   and GNU Make 4.4.1).
2. Download the Node 24.22.3 and ICU 79.1 Termux packages and verify their
   package SHA-256 values from `runtime/manifest/runtime.json`.
3. Download the official VS Code Server 1.148.0 Linux AArch64 archive for the
   commit in `runtime/manifest/patches.json`; extract safely and verify both
   version and commit in `product.json` before touching server files.
4. Apply both exact-byte patches. Each patch checks descriptor hash, upstream
   source hash, replacement occurrence count and resulting file hash. A base
   mismatch aborts; no fuzzy patching is permitted.
5. Fetch the five upstream addon sources from full Git commit pins or the
   npm tarball with its SHA-512 SRI. Verify each source package and the matching
   package in the server archive. Fetch only the exact, SRI-pinned
   `node-addon-api` headers needed by each build; runtime JS dependencies remain
   those from the official server archive. Compile against the pinned Termux
   Node headers using the pinned node-gyp source lock.
6. Run Rust tests and build the project `vsda` Node-API addon using the
   committed `Cargo.lock` and `--locked`; run its WASM interop tests.
7. Stage Node, ICU libraries, the Linux-platform compatibility shim, the
   official server tree and all six native modules. Remove any glibc/musl
   optional `@parcel/watcher` prebuild packages so its pinned loader falls back
   to the locally built Bionic `build/Release/watcher.node`. Run module
   load/functional smoke tests and inspect ELF architecture, interpreter and
   dynamic dependencies for glibc requirements.
8. Invoke `packaging/build-deb.sh`. That stage rechecks runtime, addon,
   patch and server identity data before `dpkg-deb` emits the `.deb`.
9. Install and remove the generated package inside the Termux container. The
   package's `postinst` verifies Node 24.22.3 and the Linux platform shim; a
   sentinel confirms that `$HOME/.vscode-server` is unchanged.
10. Repeat the complete build in a second clean container. Require the two
    `.deb` files and deterministic build-provenance reports to be byte-for-byte
    identical, then upload the package, provenance and SHA-256 sidecar.

## Reproducibility and release gates

The source versions, Node/ICU package hashes, five upstream addon output hashes
and header-package SRI values are pinned. The Rust `vsda` output hash is
explicitly pending its first CI build; that build records the hash, and the two
clean builds must still match byte-for-byte before artifact publication. The
Termux container is pinned by digest; compiler and package-manager versions
are checked. The official server archive
is commit-pinned and its `product.json` plus patched-file hashes are checked;
its whole-archive SHA-256 is emitted by the build for promotion into
`ci/toolchain.lock.json` (`server_archive.sha256`) once the first official
download has been observed. The build intentionally
fails if a pinned package is unavailable or a source/binary hash differs. Do
not silently refresh hashes to make a failed build pass.

A successful single CI build proves that the workflow produced a package; it
does not alone prove bit-for-bit reproducibility. Reproducibility requires two
independent builds from the same commit with matching `.deb` hashes. Device
installation, update/removal behavior and a real Remote-SSH connection remain
separate release gates.

The VS Code Server patch base hashes currently carry
`probe_backup_unverified_against_upstream` provenance. The first official
archive build is expected to verify them; if either differs, the build must
stop and the base provenance/patch must be reviewed before proceeding.
