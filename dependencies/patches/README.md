# Upstream patches

Store only project-maintained compatibility patches here. Each patch has a
stable identifier, target product/version/commit, reason, exact source/result
SHA-256 values, and a descriptor whose own SHA-256 is recorded in
`runtime/manifest/patches.json`.

## Descriptor format

Descriptors are JSON records for `exact_byte_replacement`, not unified diffs.
They record `target_file`, `expected_source_sha256`,
`expected_result_sha256`, `expected_occurrences`, `find`, `replace`, and
`base_provenance`.

`base_provenance` is chain-aware:

- The first patch for a target must use `verified_upstream`.
- Every later patch to the same target must use
  `verified_prior_patch:<previous-patch-id>` and its source hash must equal the
  previous patch's result hash.

The manifest validator checks descriptor hashes, target identity, source/result
hash agreement, and chain provenance. `tools/apply_patches.py` applies ordered
patches to each target in memory and writes only the final target bytes into a
new staging directory. It never edits the input server tree in place.

## Current patch chain

`out/server-main.js` has three ordered patches:

1. `server-main-node-options` removes the `NODE_OPTIONS` denylist entry.
2. `bionic-disable-agent-host` disables server-managed Agent Host startup; its
   base is the result of patch 1.
3. `bionic-disable-copilot-sandbox-certificate-commands` disables the Copilot
   sandbox certificate command; its base is the result of patch 2.

`out/vs/workbench/api/node/extensionHostProcess.js` has the independent
`extension-host-node-options` patch, based directly on the pinned upstream
file. All four descriptors target VS Code Server 1.148.0 commit
`661626d0e72f97806550790a98fb87116c9db825`.

The exact-byte application tool and final-chain verification are exercised by
the Python tests and packaging entrypoint. A matching SHA-256 proves byte
identity with the recorded input, not by itself upstream authenticity; the
pinned server archive digest and first-patch provenance establish that boundary.
