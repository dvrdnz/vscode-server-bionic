# Finalization status

This snapshot contains the Termux AArch64 runtime assembly, native-addon build
integration, Rust `vsda` N-API adapter, package lifecycle, manifests, and CI
validation.

## Proven locally

- The official VS Code Server 1.148.0 archive for commit
  `661626d0e72f97806550790a98fb87116c9db825` was downloaded. The build reported
  `SERVER_ARCHIVE_OK` against the SHA-256 pin in `ci/toolchain.lock.json`.
- Both exact-byte server patches applied successfully to the downloaded
  official archive.
- All five upstream native addon builds completed on Termux AArch64. Their
  output hashes were emitted by the local build.
- The Rust `vsda` crate passed four unit tests; the release CLI built; the N-API
  feature passed `cargo check` and release compilation.
- The resulting `vsda.node` was ELF64 AArch64 Android API 24. Its SHA-256 was
  `7fd0cfbfc33360052c11ab961158db730a868e75f109cd0229a87e202e55501b`.
- Rust N-API/WASM interop reported 18 PASS and 0 FAIL with
  `VSDA_NATIVE_ORIGINAL=skip`. This does not prove C++-original equivalence.
- Repository manifest, patch, shell, packaging, and path-guard checks passed
  in the local review workspace.

## Corrected build safeguards

- `rust-std-aarch64-linux-android` is separately version-pinned to `1.100.0-1`
  in `ci/toolchain.lock.json`, installed at that exact version, and checked
  before Cargo compilation.
- The assembly requires a Docker/Podman marker and an exact `TERMUX_IMAGE`
  reference matching the image digest in the lockfile. This check occurs
  before creating the build directory or invoking `pkg update` / `pkg install`.
- The clean image's initial bootstrap does not include Python. The assembly
  now reads the image, digest and Android Rust-std pin with a strict Bash-only
  lock reader, performs container/path checks, and only then installs Python
  with the rest of the build toolchain. Python's pinned version check remains.
- A dedicated regression test covers missing container markers, missing image
  identity, and a mismatched image reference.
- A separate regression test runs the early lock reader with Python absent and
  rejects duplicate, missing, escaped and nested lock values.

- The complete `ci/toolchain.lock.json` byte sequence is SHA-256-pinned and
  checked before package operations. `TMPDIR` is canonicalized and constrained
  to `PREFIX/tmp` before it is created. Regression tests cover tampered lock
  content, external TMPDIR values, symlink escapes, and both Docker environment
  handoffs.
## Still open

- The full assembly has not been rerun from its beginning after the Rust
  standard-library correction. The manual Rust build and interop checks are
  successful, but no complete staged package resulted from that run.
- The CI run that exposed the missing spdlog header predates the recursive
  submodule initialization fix. A new GitHub Actions run must confirm it.
- The corrected CI workflow has not yet completed a full Termux build.
- No installable `.deb`, successful package install/remove test, or two-build
  reproducibility comparison is available.
- The six addon output hashes remain pending review and promotion into
  `runtime/manifest/addons.json`.
- Extension installation, debugger integration, restart persistence, and
  long-duration stability remain unverified.

This repository state is not a release. Do not install or publish a `.deb`
until the complete CI, package, and release gates pass.
