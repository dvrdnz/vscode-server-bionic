# Release contract

## Release contents

A release is expected to contain:

- The Termux `.deb` package for the declared architecture.
- Runtime/addon payload archive(s), if distributed separately.
- `RELEASE-MANIFEST.json`.
- `SHA256SUMS`.
- Build and integration test reports.

Exact asset names and package versioning will be finalized before the first
release.

## Release gates

A release must not be published unless all applicable gates pass:

1. All manifest files parse and validate.
2. Every shipped binary has a declared version, architecture, provenance,
   and SHA-256 digest.
3. Every upstream dependency is pinned to a full immutable commit ID.
4. Every patch is identified, hashed, and associated with its target.
5. ELF architecture, interpreter, and dynamic dependencies are inspected.
6. Native addon load and functional tests pass on the supported Termux target.
7. Remote-SSH integration tests pass on the declared VS Code Server commit.
8. The package install/update/rollback behavior is verified.
9. Two clean Termux-container builds from the same commit produce byte-for-byte
   identical `.deb` files.
10. The generated package passes install/removal checks in the Termux container
    and a real device Remote-SSH test.
11. The first-build `vsda` output hash and official server archive SHA-256 are
    promoted into the manifests; no pending hash is allowed in a release. The
    release build compares every built addon with its pin and fails closed on
    a mismatch.
12. Release assets match the published checksums.

A GitHub Actions run on a generic Linux runner is not proof of Android/Bionic
runtime compatibility. Device-side evidence must be attached to the release
or its verification report. The procedure that produces this evidence is
defined in [DEVICE-EVIDENCE.md](DEVICE-EVIDENCE.md).
