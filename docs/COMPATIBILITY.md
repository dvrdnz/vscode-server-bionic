# Compatibility matrix

This document records verified compatibility, not intended compatibility.

| Dimension | Current evidence |
|---|---|
| Device OS | Android 16, Termux |
| Architecture | AArch64 / arm64 |
| Runtime | Node.js 24.22.3 Bionic build, SHA-256 `fafd27f8eb01e56748bd3dda7a760f055b1ed55ceb438128f42ef8dfe8bf4763` |
| VS Code Server | 1.148.0 |
| Server commit | `661626d0e72f97806550790a98fb87116c9db825` |
| Release package | `vscode-server-bionic_1.148.0-1_aarch64.deb`, built by CI run 47185488374, installed, upgraded, rolled back and removed on the device |
| Remote-SSH | Connection, remote terminal and extension host verified on the device against the release package |
| Native addons | Seven upstream Bionic addons built, pinned by output hash, loaded and tested on the device (`ADDON_SMOKE_OK`), and byte-identical to the pinned values in `runtime/manifest/addons.json` |
| Remote-SSH bootstrap utility | Termux `getconf` 0.6-1 declared as a package dependency; the install-time check requires `LONG_BIT=64` and the device reported 64 |
| Extension signatures | Not required by the Bionic server profile; the compiled `downloadExtension()` method forces the verification flag false before the downloader call and rejection branch, then the `vsce-sign` package is removed. The client-side UI default is not changed |
| Kerberos authentication | The `kerberos` addon is built in link mode against the Termux MIT krb5 libraries; the loader resolves them at load time. A Negotiate challenge completed on the device (`NEGOTIATE_OK`) and carries over to the release package through the byte-identical payload proof |
| Kept upstream tools | The VS Code `rg`, the Copilot SDK `rg` and `tgrep` are statically linked against musl and carry no C library dependency, so they need no Bionic ABI. Digest and static classification are re-verified per build; device-level invocation is verified (3 of 3 `TOOL_OK`) |
| Rust `vsda` N-API | Built on Termux AArch64; 4 Rust tests passed; N-API/WASM interop 18 PASS / 0 FAIL with C++ original skipped; the binary is pinned by output hash |
| ICU | 79.1 Termux package and six bundled-library SHA-256 values recorded in the runtime manifest; the packaged runtime produced no `bionic-icu` warning on the device |
| Payload identity | The installed release payload is byte-identical to the verified bootstrap payload: 16 digests (Node, two shims, six ICU libraries, seven addons), each file owned by the installed package through `dpkg -L` |

The evidence above comes from a single test environment. It is not a claim
of compatibility with every Android release, device, Termux package set, or
VS Code Server commit. The full CI package build completed in run 47185488374.

## Known limitations and open verification

- The Remote-SSH client starts an additional **exec server** on the remote host.
  It is a small platform-specific binary that the client downloads
  (`platformDownloadPath`) and uses to manage the extensions on the remote from
  the client side. On this device the client detects the distribution as musl,
  because Bionic has no glibc, and downloads `cli-alpine-arm64`. That binary
  does not start, because Bionic is neither glibc nor musl, and the client
  reports `This machine does not meet Visual Studio Code Server's
  prerequisites`. The VS Code server itself is unaffected: the client finds
  the existing installation and the session works. Only the client-side exec
  server path is unavailable.
- The Remote-SSH client locates the packaged server under
  `<serverInstallPath>/.vscode-server/bin/<commit>`. When the package is
  removed, that directory is gone as well, the client falls back to
  installing the official glibc server and the connection retries
  indefinitely. The package therefore has to stay installed for the remote
  session to work.
- The GitHub Copilot extension cannot be loaded on the Bionic server. The
  extension host aborts the load of the extension bundle with `SyntaxError:
  Invalid or unexpected token`; in a plain node process with a stubbed
  `vscode` module the bundle fails with a `TypeError` while its top-level
  code is evaluated. A differential test on the device produced the same
  failure with and without the Bionic loader hook, so the loader hook is not
  the cause. Only that extension is affected; the server and the other
  extensions load and run.
- File watching can hit inotify `ENOSPC` when opening a very large home
  workspace. The packaged source-level fallback to recursive Node `fs` polling
  handles the native ENOSPC without allocating more inotify watches. The
  fallback was verified on the device against the real kernel limit (80000
  directories) and kept reporting the change. Polling is slower and can miss
  transient changes between scans. The default interval is 1000 ms and can be
  configured with `BIONIC_WATCHER_POLL_INTERVAL_MS` (250-60000 ms).
- The kerberos addon links the MIT krb5 libraries from the Termux `krb5`
  package and reads its client configuration from `$PREFIX/etc/krb5.conf`,
  because `/etc/krb5.conf` does not exist on Android.
- Extension **installation** is verified on the device (unsigned VSIX
  `bionic-smoke`, installed and listed), and extension **execution** is
  verified as well: with the release package installed, the extension host
  activated the test extension on `onStartupFinished` without an error, and
  the extension wrote its marker file
  (`44-v9-extension-execution.log`, recorded on 2026-12-04).
  Signature/certificate verification is intentionally not required by the
  Bionic profile.
- Debugging and language-server workflows have not been verified.
- Restart persistence and long-duration stability have not been verified.
- `dpkg` removes directories only when they are empty. A file that the server
  install leaves behind, for example `vscode-server.tar.gz`, keeps the
  directory alive and makes the removal check fail even though every package
  file was removed. The check is therefore run on a cleaned tree.