# Verification status

## Source-level checks

The source-level validation suite checks manifests, exact-byte patch application,
watcher fallback behavior, native artifact inventory policy, extension exclusion,
extension-signature transformation fixtures, packaging contracts, Termux prefix
layout, `getconf`, and build-path/container guards.

These tests are synthetic or source-level checks. They do not substitute for a
complete AArch64 Termux assembly or a physical-device test.

## Current evidence boundary

- Manifest and patch-descriptor validation: run by `tools/validate_manifests.py`.
- Patch-chain application and final-file verification: tested by the Python
  suite and used by packaging.
- Native artifact inventory: 25 entries; 8 replace, 14 remove, 3 keep; no
  unresolved or conditional dispositions.
- Addon output hashes: seven learned from the successful CI run
  `46871197625` and reproduced by every build; they stay unpinned in the
  manifest because the release hash mode requires `release_ready`, which in
  turn requires the device evidence.
- Required release evidence: fifteen flags; three are closed by the CI run
  `46871197625` (assembly completed, two builds byte-identical, signature
  policy verified against the upstream bundle), twelve remain false.
- Full pinned-container assembly, native addon compilation, `.deb` build and
  bit-for-bit two-build comparison: demonstrated by the CI run `46871197625`
  on commit `9804e0b`.
- Physical Termux/Remote-SSH validation: partially demonstrated on the declared
  target (Poco X7 Pro, Android 16, SDK 36) with the candidate package
  `vscode-server-bionic_1.148.0-1~bootstrap_aarch64.deb`, digest
  `d38cd8e42a6f8869177f43eaaab6833c808f7a1c30c04487c89c112f90c80b6a`.
  Closed so far: V2 (all seven native addons load), the `getconf` half of V3,
  V4 (Kerberos Negotiate challenge against a local MIT KDC on the device),
  V6 (no `bionic-icu` output), V7 (the three kept native tools) and V11 (the
  installed addon digests match the manifest). Open: the Remote-SSH client log
  of V3, V5, V8, V9, the V10 upgrade and rollback, and the V1 removal.
  The procedures that close the remaining gates are defined in
  `DEVICE-EVIDENCE.md`.

See `ARCHIVE-DEEP-AUDIT-20261201.md` for the archive input digest, defects found,
corrections applied, and exact evidence boundary.
