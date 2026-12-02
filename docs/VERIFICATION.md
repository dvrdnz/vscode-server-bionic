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
- Physical Termux/Remote-SSH validation: not yet demonstrated. The procedures
  that close the eleven device gates are defined in `DEVICE-EVIDENCE.md`.

See `ARCHIVE-DEEP-AUDIT-20261201.md` for the archive input digest, defects found,
corrections applied, and exact evidence boundary.
