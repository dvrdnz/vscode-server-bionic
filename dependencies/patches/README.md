# Upstream patches

Store only project-maintained compatibility patches here. Each patch must
have:

- A stable identifier.
- Its target project, version, and pinned upstream commit.
- A short reason for the change.
- A patch descriptor file under this directory.
- The descriptor file's SHA-256 recorded as `sha256` in
  `runtime/manifest/patches.json`.
- A test demonstrating the required behavior.

## Descriptor format

The current descriptors are JSON records for an exact byte replacement, not
unified-diff files. Each descriptor records:

- `target_file`: path relative to the VS Code Server root.
- `expected_source_sha256`: required SHA-256 before applying the replacement.
- `expected_result_sha256`: required SHA-256 after applying the replacement.
- `expected_occurrences`: exact number of occurrences of `find` required.
- `find` and `replace`: UTF-8 byte strings represented as JSON strings.
- `base_provenance`: provenance status of the source file used to derive the
  replacement.

An application tool must reject a mismatched source hash, an unexpected
occurrence count, or a mismatched result hash. It must not modify the source
file in place without an explicit staging/backup strategy.

## Current patch purpose and evidence

Both current patches remove `NODE_OPTIONS` from the environment-variable
denylist in the VS Code Server process-environment filtering functions. This
allows the Node runtime options configured by the Bionic launcher to propagate
to child Node processes.

The exact replacement was verified against the probe backup and resulting
file hashes. The probe backups have **not** been authenticated against the
official upstream server artifact. The pinned server commit identifies the
intended target; it does not by itself prove that the backup files were
pristine upstream files.

Do not treat these descriptors as executable patches until a strict
application tool and upstream-base verification are in place.

Do not add a patch merely to duplicate an upstream change.
