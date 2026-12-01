# Patch application tool

`tools/apply_patches.py` applies manifest-registered `exact_byte_replacement`
patches into a **new, separate staging directory**. It never writes to the
provided VS Code Server tree and refuses to overwrite an existing staging path.
Multiple ordered patches may target the same file; they are applied in manifest
order and each patch's source hash must match the preceding result.

## Apply

Run from the repository root:

```sh
python3 tools/apply_patches.py \
  --server-root /path/to/vscode-server \
  --manifest runtime/manifest/patches.json \
  --patch-dir dependencies/patches \
  --repo-root . \
  --staging-dir /path/to/new-patch-staging
```

The server root must contain `product.json` with matching `version` and
`commit`. The manifest's repository-root-relative `file` and `sha256` fields
authenticate each descriptor; `--repo-root` anchors those paths, and
`--patch-dir` restricts descriptors to the patch directory.

The tool verifies descriptor hashes, server identity, source hashes, exact
occurrence counts, and each intermediate result hash before staging the final
bytes. A file already matching the final result hash is accepted as already
patched. Symlink targets, unsafe paths, duplicate patch IDs, broken patch
chains, descriptor hash mismatches, and pre-existing staging destinations are
rejected.

The staging directory contains **only the patched target files**, preserving
their relative paths. It is not a complete VS Code Server installation and
must not be activated directly.

## Verify an already-patched server

Packaging verifies the final result hash once per target, using the last
patch in each ordered chain:

```sh
python3 tools/apply_patches.py \
  --server-root /path/to/patched-vscode-server \
  --manifest runtime/manifest/patches.json \
  --patch-dir dependencies/patches \
  --repo-root . \
  --verify-final
```

This mode is read-only. It verifies descriptor hashes, product identity,
chain continuity, and the final on-disk hash for each target. It does not
compare a completed file against intermediate patch result hashes.

## Provenance boundary

The first patch for a target must be based on the verified upstream archive.
Later patches must explicitly name the preceding patch result as their base.
`probe_backup_unverified...` provenance remains unverified and is reported as
such; a commit identifier alone does not authenticate a backup file.

## Tests

```sh
python3 -m unittest discover -s tests -p 'test_apply_patches.py' -v
```
