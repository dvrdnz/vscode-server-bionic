# vsda interop fixtures

This directory contains the JS reference, extracted constants, the decrypted
WASM reference module, its original glue module and `interop-test.js`. The
AArch64/Bionic build sets `VSDA_NATIVE_ORIGINAL=skip` because the archived
legacy C++ fixture is x86-64. The newly built Rust N-API addon is tested against
WASM and through its own signer/validator round trips.
