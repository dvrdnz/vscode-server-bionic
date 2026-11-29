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
| Native addons | Five upstream Bionic addons loaded and tested in the development copy |
| Rust `vsda` N-API | Source and lockfile present; CI build/load not yet verified |
| ICU | 79.1 Termux package and six bundled-library SHA-256 values recorded in the runtime manifest; package runtime test pending |

The evidence above comes from a single test environment. It is not a claim
of compatibility with every Android release, device, Termux package set, or
VS Code Server commit. The new CI workflow has not yet completed a build.

## Known limitations and open verification

- File watching can hit inotify `ENOSPC` when opening a very large home
  workspace. A smaller workspace was observed to receive live file updates.
- Extension installation and extension execution have not been verified.
- Debugging and language-server workflows have not been verified.
- Restart persistence and long-duration stability have not been verified.
- The official server archive has not yet been checked against the patch base
  hashes in the new build pipeline.
- No installable `.deb` has yet been produced or installed on the Android
  device; a real packaged Remote-SSH test remains open.
