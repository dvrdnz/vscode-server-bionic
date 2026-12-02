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
  from pinned source in link mode. It builds and loads on Bionic in the CI run
  `46871197625`; the device check is covered by procedure V2 of
  `docs/DEVICE-EVIDENCE.md`.
- The Bionic signature-policy implementation now targets the compiled
  `downloadExtension()` call path in `out/server-main.js` and forces the local
  verification flag false before both the downloader and rejection branch.
  The transformation was applied to the complete upstream 1.148.0 bundle in
  the CI run `46871197625`; the build fails closed if the expected compiled
  method shape differs.
- The native ELF policy has no remaining `unresolved` dispositions. The release
  gate remains closed. The CI run `46871197625` built the package twice in
  independent containers and produced byte-identical `.deb` files, which closes
  three of the fifteen evidence flags: the Termux AArch64 assembly, the
  byte-identical rebuild and the exact upstream signature validation. Twelve
  flags remain false: the seven pinned addon output hashes, the package
  install/remove, the device runtime smoke, Remote-SSH, the Kerberos
  Negotiate challenge, `getconf`, the large-workspace watcher fallback, the ICU
  warning, the kept-native ABI proof, the PTY lifecycle, the extension
  installation and the package upgrade/rollback. `docs/DEVICE-EVIDENCE.md`
  defines one procedure per open gate.
- VS Code Server 1.148.0 startup and Remote-SSH connection.
- Interactive remote terminals, remote file editing, and live file watching
  in a smaller workspace. The native watcher now has an ENOSPC-triggered
  recursive `fs` polling fallback (default interval 1000 ms, configurable via
  `BIONIC_WATCHER_POLL_INTERVAL_MS` from 250 to 60000 ms); large-home device
  validation remains open.
- The project-owned Rust `vsda` adapter built as an Android/Bionic N-API
  addon. Four Rust unit tests passed; the release CLI and N-API library built;
  the N-API/WASM interop harness reported 18 PASS and 0 FAIL. The C++ original
  comparison was explicitly skipped on AArch64.

The local assembly attempt downloaded and verified the pinned official server
archive, applied all four pinned exact-byte server patches (the two Node-options patches and the two Model 3 patches), and built the five upstream addons.
The first CI preflight then exposed a lock mismatch: the Termux container had
Rust/Cargo 1.100.1 while the lock required 1.100.0. The compiler lock is now
corrected to 1.100.1; the Android std package is pinned separately to the
version Termux currently publishes, 1.100.1. Rust tests/build and local interop
checks passed separately, but the
complete assembly has not yet been rerun to package completion. Fifteen release
evidence gates are now enforced in the native-artifact manifest; a package
cannot be marked release-ready by pinning hashes alone.

The CI workflow previously failed because the isolated spdlog checkout lacked
its vendored submodule; recursive initialization is now in place but not yet
confirmed by a new build. The CI path also no longer depends on local
`native/vsda-re/` research artifacts: the committed N-API/CLI smoke test is
self-contained. No installable `.deb` or reproducibility result is available.

## Compatibility and limitations

The currently verified target is Android/Termux AArch64.

Remote-SSH bootstrap depends on Termux `getconf` 0.6-1; the package declares
it as a dependency and `postinst` verifies `getconf LONG_BIT=64`.

Kerberos and Negotiate proxy authentication depend on the Termux `krb5`
package, which the installed package now declares as a dependency. MIT krb5
reads its client configuration from `$PREFIX/etc/krb5.conf`, because
`/etc/krb5.conf` does not exist on Android.

The native watcher now falls back to recursive Node `fs` polling when it reports inotify `ENOSPC`. Polling avoids additional inotify watches but is slower and can miss changes that occur entirely between scans; large-home device validation remains open. Extension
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
- [Regression tracker (2026-12-01)](REGRESSION-TRACKER.md)
- [Independent archive audit (2026-12-01)](ARCHIVE-DEEP-AUDIT-20261201.md)
- [Forensic project reconstruction (2026-12-01)](FORENSIC-RECONSTRUCTION-20261201.md)
- [Release contract](docs/RELEASE.md)

## License

The license in this repository applies to project-owned material.
Third-party components retain their respective licenses and notices.
