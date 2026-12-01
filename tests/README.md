# Tests

Tests are grouped by evidence boundary:

- `test_apply_patches.py`: exact-byte patch ordering, hash checks, staging and path safety.
- `ci/`: manifest contracts, toolchain bootstrap, container/path guards, Model 3 policy, native ELF inventory, and packaging pipeline checks.
- `native/`: committed self-contained N-API/CLI smoke tests for the Termux assembly, plus `bionic-watcher-fallback.test.cjs` for ENOSPC-triggered polling, create/update/delete events, ignore rules, unsubscribe and unrelated-error preservation.
- `packaging/`: Debian package fail-closed and Termux-prefix layout checks.
- Device-side tests: must run on a real supported Termux/Android target.

The local `native/vsda-re/` research harness is ignored by Git and is not a CI
input. Its historical C++/WASM interoperability result is separate evidence;
CI does not depend on its extracted binaries or WASM assets.

A generic Linux CI runner may validate metadata and build scripts, but cannot
substitute for Bionic device-side integration tests.
