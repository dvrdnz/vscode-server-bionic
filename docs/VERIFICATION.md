# Verification and evidence

## Evidence categories

- **Proven:** directly exercised and supported by recorded output.
- **Not proven:** not exercised or lacking sufficient evidence.
- **Open:** requires further investigation or a decision.

## Existing development-copy evidence

**Proven:** Node 24.22.3 runs on the target Android/Bionic device; the five
upstream native addons have been built and loaded on-device; the node-pty
server-package smoke test spawned a PTY and returned exit code 0; VS Code Server
1.148.0 established a Remote-SSH connection; interactive terminals and remote
file editing worked; live watching worked in a smaller workspace.

The `kerberos` addon is now a sixth upstream source in the build. It is
compiled in link mode (`--kerberos_use_rtld=false`). The upstream package
defaults to runtime-loading mode, in which it hardcodes the library names
`libgssapi_krb5.so.2`, `libkrb5.so.3` and `libcom_err.so.2` and opens them
with `dlopen` when the module loads. Termux ships MIT krb5 1.22.3 with
`libcom_err.so.3` and no `libcom_err.so.2`, so that addon would fail to load
on Termux with "Opening library libcom_err.so.2 failed". Link mode leaves the
library names to the linker and keeps the transitive com_err dependency with
the loader.

Evidence gathered in this workspace:

- The Termux `krb5` 1.22.3 package for aarch64 was downloaded and inspected.
  It provides `libgssapi_krb5.so.2`, `libkrb5.so.3` and `libcom_err.so.3`
  under `$PREFIX/lib`, the build headers `gssapi/gssapi.h`,
  `gssapi/gssapi_generic.h` and `gssapi/gssapi_krb5.h`, and the client
  configuration at `$PREFIX/etc/krb5.conf`. The package replaces the former
  `krb5-dev` package, so no separate header package exists.
- A local x86-64 build with the same source, the same `node-addon-api` 6.1.0
  headers and the same node-gyp invocation was produced against the exact
  Node 24.22.3 headers. In link mode the addon declares `libgssapi_krb5.so.2`
  and `libkrb5.so.3` as dynamic dependencies, references the GSS entry points
  directly and contains no `dlopen`/`dlsym` reference at all.
- `require('kerberos')` loads the addon in both modes; in runtime-loading mode
  the load-time availability check additionally fails on a system that lacks
  `libcom_err.so.2`.

The Bionic build itself and a Negotiate or Kerberos proxy challenge on the
device are **not proven** yet.

## Local assembly and Rust evidence

**Proven:** The local assembly downloaded the pinned VS Code Server 1.148.0
archive and reported `SERVER_ARCHIVE_OK`; both exact-byte patches applied; all
five upstream native addon builds completed and emitted output hashes.

The Rust toolchain initially had `rustc` 1.100.0 paired with an older Android
standard-library package. After installing
`rust-std-aarch64-linux-android` 1.100.0-1, the standalone target probe passed
with `rust-std-ok`. The following commands then completed successfully:

- `cargo test --locked`: 4 passed, 0 failed.
- `cargo build --locked --release --bin vsda-cli`: passed.
- `cargo check --locked --features napi --lib`: passed.
- `cargo build --locked --release --features napi --lib`: passed.

The resulting `vsda.node` was ELF64 AArch64, Android API 24, NDK r30. Its
SHA-256 was
`7fd0cfbfc33360052c11ab961158db730a868e75f109cd0229a87e202e55501b`.
The interop harness reported **18 PASS, 0 FAIL**. It used
`VSDA_NATIVE_ORIGINAL=skip`; therefore the C++-original comparison was not run.
Rust commands were run separately after the assembly stopped, not as part of a
successful complete assembly.

## Repository and CI contract checks

The uploaded working-tree snapshot had previously passed manifest validation,
Python syntax checks, Node smoke-test syntax, shell syntax, patch tests,
packaging fail-closed checks, build-path checks, pipeline-contract checks,
Termux package-prefix checks, and workflow YAML parsing.

After the bootstrap correction in the review workspace, the following were
rerun successfully: shell syntax for the assembly, guards and CI tests; the
Python-free lock-reader test (including duplicate, missing, escaped and nested
field rejection); container-guard and build-path tests; pipeline-contract and
packaging tests; all 8 Python unit tests; manifest validation; and workflow
YAML parsing. These are repository-level checks, not a run inside the pinned
Termux image.

The updated regression suite additionally verifies the complete toolchain-lock
SHA-256 before package operations, rejects a modified lock file, checks that
`TMPDIR` remains under `PREFIX/tmp` before creation, and requires both Docker
build invocations to pass the pinned `TERMUX_IMAGE`. These checks passed in the
local review workspace; they do not substitute for the pinned Termux build.
## Not proven

- The complete assembly has not completed after the Rust standard-library
  correction; no full staging tree or installable `.deb` has been produced.
- The GitHub Actions build failed on an earlier commit because the isolated
  spdlog checkout did not contain its vendored header submodule. Recursive
  submodule initialization is now in the source, but the fix has not yet been
  validated by a new CI run.
- Two independent CI builds have not been compared byte-for-byte.
- No `.deb` installation, upgrade, removal, or packaged Remote-SSH connection
  has been tested on the Android device.
- C++-original interoperability with the Rust N-API addon has not been tested
  on a compatible x86-64 host.

## Open gates

1. Run the complete assembly inside the exact pinned Termux container.
2. Review all seven emitted addon hashes, promote them into the manifest, and
   rerun in release mode.
3. Complete the CI package install/remove test and compare two independent
   builds byte-for-byte.
4. Install the release package on Termux AArch64 and verify Remote-SSH while
   confirming the existing `$HOME/.vscode-server` remains unchanged.
