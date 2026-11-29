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
- Functional tests for five Bionic native addons.
- Reference C++/WASM interoperability tests for `vsda`; the Rust N-API addon has not yet been built and loaded.
- VS Code Server 1.148.0 startup and Remote-SSH connection.
- Interactive remote terminals and remote file editing.
- Live file watching in a smaller workspace.

These results describe a development test environment. The full Termux CI
assembly and `.deb` packaging workflow is now present, including two clean
builds compared byte-for-byte and a Termux-container install/removal test. It
has not yet completed a GitHub Actions run; no installable `.deb` is currently
available. The first CI build must also establish the Rust `vsda` output hash
and the official server archive SHA-256 before release.

## Compatibility and limitations

The currently verified target is Android/Termux AArch64.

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
