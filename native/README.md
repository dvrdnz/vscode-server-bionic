# Native components

The runtime contains five upstream native addons and the project-owned Rust
`vsda` Node-API adapter. Exact upstream revisions and the five existing upstream
addon output hashes are listed in `dependencies/upstream.lock.json` and
`runtime/manifest/addons.json`. The Rust `vsda` output hash is pending its first
Termux CI build and is recorded in build provenance before it is promoted into
the manifest.

`vsda-rs/` is the Rust implementation and N-API boundary. `vsda-re/` contains
only the reference assets and interop harness required by CI. The Rust crate is
built with its committed lockfile and `cargo --locked`; no device-side build is
needed after installation.
