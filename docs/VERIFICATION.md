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

The `vsda` reference harness has previously reported 11 PASS for C++/WASM
interop and 6 PASS for WASM-only tests. Those are reference tests, **not** proof
that the Rust N-API addon was built or loaded. No Rust `vsda.node` binary was
available in the earlier build evidence.

## Implementation checks in this repository snapshot

The full runtime assembly script, exact patch gate, native build steps, Rust
build/interoperability steps, Debian packaging stage and two-clean-container
CI workflow are present in source. The assembly explicitly removes any
platform-specific glibc/musl Parcel watcher optional prebuild so the verified
local Bionic build is selected. Their existence is not equivalent to a
successful execution.

The following local checks have passed in the implementation workspace:

- Manifest validation, including toolchain/workflow pin consistency
- Python bytecode compilation for the patch, extraction and validation tools
- Node syntax check for the addon smoke test
- Bash and POSIX shell syntax checks for build and maintainer scripts
- Fail-closed packaging test for an incomplete staging tree
- YAML parse and job-structure check for `.github/workflows/ci.yml`
- Exact patch application against the uploaded probe-backup files, producing
  the expected result hashes

The last item validates the patch mechanism and those uploaded backups only;
it does **not** establish that the same source hashes exist in Microsoft's
official archive.

## Not proven

- The official Microsoft archive has not yet been downloaded in this session;
  its base file hashes have not been compared with the two patch descriptors.
- The five native addon source builds have not been run by this CI pipeline.
- The Rust `vsda` N-API build and interop harness have not been run in the
  Termux CI container.
- No complete staging tree or installable `.deb` has been produced by the new
  pipeline.
- No package installation, upgrade, removal or Remote-SSH connection has
  been tested using the `.deb` itself.
- Two independent CI builds have not yet been compared.

## Open gates

1. Verify the official server archive's source hashes. The patch descriptors
   explicitly mark their base provenance as
   `probe_backup_unverified_against_upstream`; any mismatch must stop the
   build and trigger review.
2. Run the new CI workflow. It must build all six native modules, pass Rust
   tests and interop, pass the Bionic ELF scan, and produce two byte-identical
   `.deb` files.
3. Record and pin the official server archive SHA-256 from the first verified
   download.
4. Install the resulting package on the declared Termux AArch64 device, set
   `remote.SSH.serverInstallPath` to
   `/data/data/com.termux/files/usr/lib/vscode-server-bionic`, and verify a
   real Remote-SSH session while confirming the existing
   `$HOME/.vscode-server` remains unchanged.
- Termux `.deb` payload-prefix test: a synthetic package under
  `/data/data/com.termux/files/usr` is accepted, while a package containing
  an FHS `/bin` path is rejected. This guards the Termux package-root layout;
  it is not a substitute for installing the real package in Termux.
