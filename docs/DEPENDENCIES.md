# Dependency policy

## Upstream references

Third-party source dependencies are recorded in
`dependencies/upstream.lock.json`. Each entry must include:

- Name and upstream version.
- Canonical repository URL.
- Full 40-character Git commit ID.
- Patch references, if any.
- Artifact digest for the binary produced from that source.

Tags alone are not immutable pins. A tag may be recorded for readability,
but the full commit ID is authoritative.

## Fork policy

Do not maintain permanent forks of upstream projects while their source can
be consumed unchanged. Keep project-specific adapters and patches in this
repository.

If an upstream change is necessary, prefer a small, reviewable patch stored
under `dependencies/patches/`. A fork is a last resort and requires an
explicit architecture decision.

## Binary provenance

Every shipped binary must be traceable to its source, build procedure,
toolchain, and digest. A digest proves byte identity, not source authenticity
or correctness; provenance and runtime tests remain required.
