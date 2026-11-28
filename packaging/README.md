# Packaging

The Termux `.deb` packaging implementation will be added after the runtime
manifest and dependency contract are populated and reviewed.

The package must:

- Keep its files under the Termux package prefix.
- Avoid modifying the user's existing `~/.vscode-server` installation.
- Verify artifact hashes before staging or activation.
- Abort on unknown or mismatched artifacts.
- Support safe update, rollback, status, and uninstall behavior.
- Avoid requiring native build toolchains on the target device.
