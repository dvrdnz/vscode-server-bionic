# Compatibility matrix

This document records verified compatibility, not intended compatibility.

| Dimension | Current evidence |
|---|---|
| Device OS | Android 16, Termux |
| Architecture | AArch64 / arm64 |
| Runtime | Node.js 24.22.3 Bionic build |
| VS Code Server | 1.148.0 |
| Server commit | `661626d0e72f97806550790a98fb87116c9db825` |
| Remote-SSH | Connection and remote terminal verified in the development copy |
| Native addons | Five upstream Bionic addons built, loaded and tested in the development copy; `kerberos` is now a pinned Bionic source replacement awaiting its first CI run |
| Remote-SSH bootstrap utility | Termux `getconf` 0.6-1 declared as a package dependency; install-time check requires `LONG_BIT=64`; device bootstrap retest pending |
| Extension signatures | Not required by the Bionic server profile; the compiled `downloadExtension()` method forces the verification flag false before the downloader call and rejection branch, then the `vsce-sign` package is removed. The client-side UI default is not changed |
| Kerberos authentication | The `kerberos` addon is built in link mode against the Termux MIT krb5 libraries; the loader resolves them at load time. A Negotiate or Kerberos proxy challenge has not yet been exercised on the device |
| Kept upstream tools | The VS Code `rg`, the Copilot SDK `rg` and `tgrep` are statically linked against musl and carry no C library dependency, so they need no Bionic ABI. Digest and static classification are re-verified per build; device-level invocation is still unverified |
| Rust `vsda` N-API | Built on Termux AArch64; 4 Rust tests passed; N-API/WASM interop 18 PASS / 0 FAIL with C++ original skipped |
| ICU | 79.1 Termux package and six bundled-library SHA-256 values recorded in the runtime manifest; packaged runtime test pending |

The evidence above comes from a single test environment. It is not a claim
of compatibility with every Android release, device, Termux package set, or
VS Code Server commit. The full CI package build has not yet completed.

## Known limitations and open verification

- File watching can hit inotify `ENOSPC` when opening a very large home
  workspace. A source-level fallback to recursive Node `fs` polling now handles native
  ENOSPC without allocating more inotify watches. Polling is slower and can miss
  transient changes between scans. The default interval is 1000 ms and can be
  configured with `BIONIC_WATCHER_POLL_INTERVAL_MS` (250–60000 ms); large-home
  device validation remains open. A smaller workspace was historically observed to work.
- The kerberos addon links the MIT krb5 libraries from the Termux `krb5`
  package and reads its client configuration from `$PREFIX/etc/krb5.conf`,
  because `/etc/krb5.conf` does not exist on Android. A real Negotiate or
  Kerberos proxy challenge is still unverified.
- Extension installation and extension execution have not been verified. Signature/certificate verification is intentionally not required by the Bionic profile; unsigned VSIX installation still needs an end-to-end device test.
- Debugging and language-server workflows have not been verified.
- Restart persistence and long-duration stability have not been verified.
- The official server archive SHA-256 pin and exact patch application passed
  in the local assembly attempt; the full packaged server has not yet been
  exercised.
- No installable `.deb` has yet been produced or installed on the Android
  device; a real packaged Remote-SSH test remains open.
