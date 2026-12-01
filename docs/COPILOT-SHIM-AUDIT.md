# Copilot CLI shim audit (VS Code Server 1.148.0)

Upstream commit: `661626d0e72f97806550790a98fb87116c9db825`

## Consumer trace

Only `extensions/copilot/dist/extension.js` contains an upstream source reference to
`copilot-shim`. The bundled `ICopilotCLITerminalIntegration` implementation defines:

- `sYo(platform, execPath, appRoot)`: on Linux, resolves
  `dirname(process.execPath)/bin/copilot-shim/copilot`.
- `findNativeShim()`: checks that path; in production, returns it when present.
- `updateCopilotCommand()`: unless `chat.copilotCliCommand.enabled` is false,
  contributes the resolved path as the `copilot` command for the Copilot CLI terminal.

The extension's CLI terminal integration is therefore the sole source-level consumer
found in the complete upstream server payload. Model 3 excludes the entire
`GitHub.copilot-chat` extension at `extensions/copilot`; the shim has no remaining
consumer in that profile and is marked `remove`.

## ELF evidence

- SHA-256: `cee685a4e038d5e27fc51bef4d2accad18e827178fb1185ef6d94379df60a412`
- ELF: 64-bit AArch64 PIE executable
- Interpreter: `/lib/ld-linux-aarch64.so.1`
- Dynamic dependencies include `libc.so.6`, `libpthread.so.0`, `libdl.so.2`,
  `libgcc_s.so.1`, and `ld-linux-aarch64.so.1`
- GLIBC symbol requirements: through `GLIBC_2.28`

This binary is not a Bionic-native executable. The removal decision is based on its
sole consumer being excluded, not merely on its ABI incompatibility.

## Current native-artifact disposition

- `node_modules/@vscode/vsce-sign/bin/vsce-sign` is no longer a blocker. Model 3
  patches the compiled `downloadExtension()` method in `out/server-main.js` to
  force its mutable verification parameter to false immediately before the downloader
  call and later rejection branch. The complete package is then removed. The
  server-side policy overrides the client setting; the client-side UI default
  is unchanged.
- `node_modules/kerberos/build/Release/kerberos.node` is a declared Bionic
replacement, not an unresolved artifact. Its build output hash and device-level
Kerberos/Negotiate behavior remain unverified.
- The native ELF policy now contains no `unresolved` dispositions. Release remains
blocked by pending addon hashes and incomplete integration/device evidence, not by
`vsce-sign`.
