# Native components

The runtime contains six upstream native addons and the project-owned Rust
`vsda` Node-API adapter. Exact upstream revisions and the six upstream
addon output hashes are listed in `dependencies/upstream.lock.json` and
`runtime/manifest/addons.json`.

The Rust `vsda` adapter has been built and exercised on Termux AArch64/Bionic:
four Rust unit tests passed and the N-API/WASM interop harness reported 18 PASS
and 0 FAIL with the x86-64 C++ original explicitly skipped. Its output hash is
recorded in the local build evidence; the seven output hashes still require
review and promotion into `runtime/manifest/addons.json` before release.

The `kerberos` addon is built in link mode against the MIT krb5 libraries of
the Termux `krb5` package. The upstream package would load `libcom_err.so.2`
by name, which Termux does not ship, so the linker records the SONAMEs that
the target actually provides instead.

`vsda-rs/` is the Rust implementation and N-API boundary. `vsda-re/` is
user-local reverse-engineering material, ignored by Git and excluded from CI
source inputs. CI runs the committed `tests/native/vsda-napi-smoke.cjs` test
against the built addon and CLI. The Rust crate is built with its committed
lockfile and `cargo --locked`; no device-side build is needed after installation.
