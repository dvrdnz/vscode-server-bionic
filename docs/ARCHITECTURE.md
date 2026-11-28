# Architecture

## Purpose

`vscode-server-bionic` packages the compatibility layer required to run a
specific, upstream VS Code Remote-SSH Server build on Termux/Android Bionic.

The project is an integration and distribution layer. It is not a fork of the
VS Code Server and does not replace the upstream server distribution.

## Responsibility boundaries

This repository owns:

- Termux package integration and lifecycle scripts.
- Bionic-compatible runtime artifacts that this project builds or redistributes.
- The `vsda` N-API adapter maintained by this project.
- Compatibility patches required for the supported server build.
- Manifests, integrity verification, integration tests, and release metadata.

Upstream projects own their original source code and release history. Their
sources are referenced by immutable commit IDs in
`dependencies/upstream.lock.json`.

## Runtime separation

The package must not modify an existing `~/.vscode-server` installation in
place. Runtime files and any adapted server copy must be staged separately.
The original upstream server installation must remain recoverable and untouched.

## Compatibility is explicit

A successful AArch64 build is not sufficient evidence of Android/Bionic
compatibility. Native artifacts must be checked for their ELF interpreter,
architecture, NEEDED entries, and runtime behavior on Termux.

The manifests describe only verified artifacts. Unknown values remain
unpopulated rather than being inferred.
