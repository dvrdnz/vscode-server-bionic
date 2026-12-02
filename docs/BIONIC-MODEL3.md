# Bionic Model 3: ordinary server without Agent Host or GitHub Copilot

The Bionic Model 3 profile keeps the ordinary VS Code Server and Remote-SSH path,
while disabling the server-managed Agent Host and the server-main Copilot sandbox
certificate subcommands. This is an explicit product capability boundary, not a
claim that the Microsoft SDK runtime is Bionic-compatible.

Two exact-byte patches are pinned to VS Code Server 1.148.0 commit
`661626d0e72f97806550790a98fb87116c9db825`:

- `bionic-disable-agent-host`: all calls to the server Agent Host manager's
  `ensureStarted()` return a rejected Promise with a Bionic-profile error.
- `bionic-disable-copilot-sandbox-certificate-commands`: certificate commands
  return status 1 before calling the Microsoft SDK runtime resolver.

The pipeline order is upstream extraction, exact-byte patch application, reviewed
Bionic extension exclusion, native-artifact policy, and native addon builds. The
exclusion must precede native-artifact inventory because the inventory is exact:
the policy executor accepts missing entries only under the verified exclusion
manifest. The Microsoft SDK runtime binaries are independently classified as
remove by the existing Model 3 integration.

The Bionic extension exclusion manifest also removes the complete
`GitHub.copilot-chat` extension directory (`extensions/copilot`). The exclusion
executor verifies the publisher/name identity from its `package.json`, rejects
symlinked or escaping paths, removes only that exact extension, and verifies its
absence again immediately before packaging. This prevents its automatic
`onStartupFinished` activation and excludes the separate GitHub Copilot SDK,
including `runtime.node`, `cli-native.node`, and its bundled helper binaries.

The native-artifact inventory receives the same reviewed exclusion manifest. It
allows only policy entries beneath that exact excluded extension path to be absent;
all other missing or unknown ELF artifacts remain fatal. The five GitHub Copilot
extension ELF entries are classified as `remove` because the entire extension is
not shipped. This does not resolve the separate `bin/copilot-shim/copilot` entry.

The profile has not passed a full Android/Termux Remote-SSH regression test merely
because the patch application tests pass. Verify the assembled server and ordinary
Remote-SSH, terminal, file editing, and watcher behavior before release.


## Copilot CLI shim removal

`bin/copilot-shim/copilot` is only consumed by `GitHub.copilot-chat` in the upstream
`extensions/copilot/dist/extension.js` CLI terminal integration. Its resolver computes
the path relative to `process.execPath`, checks it in `findNativeShim()`, and contributes
it as the `copilot` terminal command. Since the extension is excluded from Model 3, the
shim is marked `remove`. The binary itself is an AArch64 GNU/Linux ELF with the glibc
interpreter and GLIBC requirements through 2.28; it is not a Bionic replacement.

The Kerberos addon is built from pinned source for Bionic in link mode; its upstream GLIBC artifact is replaced during assembly. Its output hash and device smoke test remain pending.

## Kept AArch64 tools

Three upstream tools are kept rather than replaced: the VS Code `rg`, the
Copilot SDK `rg` and the Copilot SDK `tgrep`. Each is classified
`static-musl` in `runtime/manifest/native-artifacts.json`. The upstream ELF
has no PT_INTERP segment, no DT_NEEDED entry and no GLIBC_ symbol version, so
it depends on no C library and needs no Bionic ABI at all. The `rg` copies are
byte-identical to each other, and so are the two `tgrep` copies.

The policy engine re-verifies the pinned upstream digest and the static
classification of every such artifact on each build, so a future upstream
archive that ships a dynamically linked binary at one of these paths fails the
build instead of being silently kept. Device-level invocation of these tools
is still unverified and `kept_native_abi_verified` remains false.

## Extension signature policy

Bionic Model 3 does not impose an extension-signing or certificate requirement.
The compiled `downloadExtension()` method in `out/server-main.js` forces its
mutable verification parameter to `false` immediately before
`ExtensionsDownloader.download()` and before the later rejection branch reuses
the flag. This overrides the client-side `extensions.verifySignature` value for
the Bionic server profile. The exact upstream `@vscode/vsce-sign` ELF is
classified as `remove`; after the ELF policy removes its binary, assembly
removes the entire package directory and verifies its absence.

This deliberately removes cryptographic publisher/signature verification. It does
not disable VSIX archive parsing, extension identity checks, path validation, or
other independent installation checks. Extensions without signatures are not
rejected for that reason. The native ELF inventory has no remaining `unresolved`
entries. `release_ready` remains false because the seven native-addon output hashes
are pending and full CI/device validation has not yet been completed.