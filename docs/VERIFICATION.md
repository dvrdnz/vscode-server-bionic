# Verification and evidence

## Evidence categories

Use these labels consistently:

- **Proven:** directly exercised and supported by recorded output.
- **Not proven:** not exercised or lacking sufficient evidence.
- **Open:** requires further investigation or a decision.

## Existing test evidence

The development test copy has demonstrated:

- Node 24.22.3 running on Android Bionic.
- Loading and functional smoke tests for `node-pty`, `@parcel/watcher`,
  `@vscode/native-watchdog`, `@vscode/sqlite3`, and `@vscode/spdlog`.
- Loading and API/interop tests for the project `vsda` N-API adapter.
- VS Code Server 1.148.0 startup and Remote-SSH connection.
- Remote interactive Zsh terminals, parallel terminal sessions, child-process
  cleanup, shell behavior, and remote file editing.
- Live file watching in a smaller workspace.

These results describe the development test copy, not yet a released package.

## Not proven

- Full extension marketplace/install/activation workflows.
- Debugger integration and language-server workloads.
- Long-running stability and restart recovery.
- Compatibility with other server commits or Android/Termux versions.
- A complete package install, update, rollback, and uninstall cycle.

## Evidence retention

For each release, retain command output, toolchain versions, source commit IDs,
artifact hashes, ELF inspection results, and device/runtime test results.
Do not convert an untested assumption into a compatibility claim.
