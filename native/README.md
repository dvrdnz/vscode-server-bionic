# Native components

The runtime contains five upstream native addons and the project-owned Rust
`vsda` Node-API adapter. Exact upstream revisions and the five existing upstream
addon output hashes are listed in `dependencies/upstream.lock.json` and
`runtime/manifest/addons.json`.

The Rust `vsda` adapter has been built and exercised on Termux AArch64/Bionic:
four Rust unit tests passed and the N-API/WASM interop harness reported 18 PASS
and 0 FAIL with the x86-64 C++ original explicitly skipped. Its output hash is
recorded in the local build evidence; the six output hashes still require
review and promotion into `runtime/manifest/addons.json` before release.

`vsda-rs/` is the Rust implementation and N-API boundary. `vsda-re/` contains
the reference assets and interop harness used by CI. The Rust crate is built
with its committed lockfile and `cargo --locked`; no device-side build is
needed after installation.
