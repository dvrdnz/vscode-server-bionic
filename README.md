# vscode-server-bionic

A separately installed Termux/Bionic compatibility package for running a
pinned Visual Studio Code Remote-SSH Server build on Android.

## Project goals

- Run the official VS Code Remote-SSH Server on Android/Termux AArch64.
- Provide tested Bionic-compatible runtime components and native addons.
- Keep the original `~/.vscode-server` installation untouched.
- Verify shipped artifacts using versioned manifests and SHA-256 hashes.
- Pin upstream dependencies to immutable Git commit IDs.
- Ship prebuilt binaries; do not require native build toolchains on the target device.

## Architecture

This repository maintains the integration layer, package lifecycle,
Bionic-specific adapters, compatibility patches, manifests, and tests.

Third-party source projects remain upstream dependencies. Their exact commits
are recorded in `dependencies/upstream.lock.json`. Permanent forks are avoided
unless upstream changes are unavoidable.

## Development status

A development test copy has demonstrated:

- Node.js 24.22.3 running on Android Bionic.
- Five upstream native addons built and loaded on-device.
- The build now includes a sixth upstream native addon, `kerberos`, compiled
  from pinned source in link mode; its first Bionic build and device check
  remain pending.
- The Bionic profile does not require signed or certified extensions. The
  signature-verification service returns the upstream documented
  "not-executed" result, the UI setting defaults to `false`, and the
  `@vscode/vsce-sign` package is removed from the payload. Unsigned VSIX files
  are therefore not rejected for lacking a signature.
- The native ELF policy has no remaining `unresolved` dispositions. The release
  gate remains closed because all seven native-addon output hashes are pending
  and the final Termux/Remote-SSH device validation has not been run.
- VS Code Server 1.148.0 startup and Remote-SSH connection.
- Interactive remote terminals, remote file editing, and live file watching
  in a smaller workspace.
- The project-owned Rust `vsda` adapter built as an Android/Bionic N-API
  addon. Four Rust unit tests passed; the release CLI and N-API library built;
  the N-API/WASM interop harness reported 18 PASS and 0 FAIL. The C++ original
  comparison was explicitly skipped on AArch64.

The local assembly attempt downloaded and verified the pinned official server
archive, applied both exact-byte patches, and built the five upstream addons.
It then stopped at the Rust stage because the installed Android Rust standard
library did not match `rustc`; after installing the matching package, the Rust
build and interop checks passed when run separately. The complete assembly has
not yet been rerun to package completion.

The CI workflow previously failed because the isolated spdlog checkout lacked
its vendored submodule. The assembly now initializes pinned submodules
recursively, but that correction has not yet been confirmed by a new GitHub
Actions build. No installable `.deb` or reproducibility result is available.

## Compatibility and limitations

The currently verified target is Android/Termux AArch64.

Kerberos and Negotiate proxy authentication depend on the Termux `krb5`
package, which the installed package now declares as a dependency. MIT krb5
reads its client configuration from `$PREFIX/etc/krb5.conf`, because
`/etc/krb5.conf` does not exist on Android.

File watching can reach inotify limits in large workspaces. Extension
installation, debugger integration, long-term stability, and package
upgrade/rollback behavior remain unverified. For the packaged server, configure
`remote.SSH.serverInstallPath` on the VS Code client to
`/data/data/com.termux/files/usr/lib/vscode-server-bionic`; this keeps the
existing `$HOME/.vscode-server` tree separate.

See:

- [Architecture](docs/ARCHITECTURE.md)
- [Compatibility](docs/COMPATIBILITY.md)
- [Build process](docs/BUILD.md)
- [Dependency policy](docs/DEPENDENCIES.md)
- [Verification status](docs/VERIFICATION.md)
- [Release contract](docs/RELEASE.md)

## License

The license in this repository applies to project-owned material.
Third-party components retain their respective licenses and notices.
