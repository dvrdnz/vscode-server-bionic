# Build process

## Policy

Release artifacts are built before installation and shipped with releases.
The target Android device must not need Clang, Rust, node-gyp, or other native
build toolchains merely to install or update the package.

Build instructions must pin:

- Upstream repository URL and full commit ID.
- Release/source version.
- Compiler, Rust toolchain, NDK/API target, and relevant build flags.
- Build dependencies and their versions.
- Output artifact names and SHA-256 digests.

## Upstream source handling

Do not commit complete upstream source trees merely to vendor dependencies.
Fetch the exact commit recorded in `dependencies/upstream.lock.json` during
the controlled build. Apply only patches maintained in this repository.

Do not update an upstream commit automatically. A dependency update requires
review, rebuild, hash refresh, and integration verification.

## Reproducibility status

Reproducible builds have not yet been established for all components.
Do not describe a build as reproducible until independent builds produce
matching outputs or documented, understood differences.
