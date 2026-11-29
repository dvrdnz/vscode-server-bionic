# Patch application tool

`tools/apply_patches.py` applies manifest-registered `exact_byte_replacement`
patches into a **new, separate staging directory**. It never writes to the
provided VS Code Server tree and refuses to overwrite an existing staging path.

## Invocation

Run from the repository root:

```sh
python tools/apply_patches.py \
  --server-root /path/to/vscode-server \
  --manifest runtime/manifest/patches.json \
  --patch-dir dependencies/patches \
  --repo-root . \
  --staging-dir /path/to/new-patch-staging
```

The server root must contain `product.json` with matching `version` and
`commit`. The manifest's repository-root-relative `file` and `sha256` fields authenticate each patch descriptor; `--repo-root` anchors those paths, and `--patch-dir` restricts descriptors to the patch directory.
descriptor. The descriptor must declare `target.product`, `target.version`,
`target.commit`, `target_file`, `operation`, `expected_source_sha256`,
`expected_result_sha256`, `expected_occurrences`, `find`, and `replace`.

The tool preflights every patch before creating output. It verifies source
hashes, exact occurrence counts, and resulting hashes. A file already matching
the declared result hash is accepted as already patched. Any other input
mismatch aborts the complete operation. Symlink targets, unsafe relative
paths, duplicate patch IDs, duplicate target files, descriptor hash mismatch,
and pre-existing staging destinations are rejected.

The staging directory contains **only the patched target files**, preserving
their relative paths. It is not a complete VS Code Server installation and
must not be activated directly. A later packaging/staging layer must assemble
and verify a complete server copy before use.

## Provenance boundary

A matching SHA-256 proves consistency with the recorded bytes, not upstream
authenticity. Descriptors whose `base_provenance` is
`probe_backup_unverified_against_upstream` remain unverified. The tool emits a
warning for such descriptors and does not upgrade their provenance.

## Tests

```sh
python -m unittest discover -s tests -p 'test_apply_patches.py' -v
```
