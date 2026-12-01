#!/usr/bin/env bash
set -Eeuo pipefail

# Build natively on the current system (on Termux, this produces Bionic/AArch64).
# It does not patch the VS Code installation or any server package.
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$ROOT"

printf '%s\n' '=== Rust core tests ==='
cargo test --locked

printf '\n%s\n' '=== Build Node-API cdylib ==='
cargo build --locked --release --lib --features napi

TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
LIB="$TARGET_DIR/release/libvsda.so"
if [[ ! -f "$LIB" ]]; then
    printf 'Expected Rust cdylib not found: %s\n' "$LIB" >&2
    exit 1
fi

DEST="${1:-$TARGET_DIR/release/vsda.node}"
mkdir -p "$(dirname "$DEST")"
install -m 0755 "$LIB" "$DEST"
printf '\nN-API addon: %s\n' "$DEST"

if command -v file >/dev/null 2>&1; then
    file "$DEST"
fi
if command -v llvm-readelf >/dev/null 2>&1; then
    llvm-readelf -h "$DEST" | grep -E 'Class:|Machine:'
    printf '\nDynamic dependencies:\n'
    llvm-readelf -d "$DEST" | grep NEEDED || true
    if llvm-readelf -d "$DEST" | grep -E 'libc\.so\.6|libstdc\+\+\.so\.6|libgcc_s\.so\.1|ld-linux' >/dev/null; then
        printf '\nERROR: glibc dependency detected; this is not a Bionic-compatible addon.\n' >&2
        exit 1
    fi
fi

printf '\n%s\n' '=== Node-API load/smoke test ==='
node - "$DEST" <<'NODE'
const addon = require(process.argv[2]);
if (typeof addon.validator !== 'function' || typeof addon.signer !== 'function') {
  throw new Error('Missing validator/signer exports');
}
const validator = new addon.validator();
const message = validator.createNewMessage('1234');
const signature = new addon.signer().sign(message);
if (message.length !== 44 || signature.length !== 47 || validator.validate(signature) !== 'ok') {
  throw new Error('Node-API smoke test failed');
}
console.log('NAPI_LOAD_OK', true);
console.log('MESSAGE_LENGTH', message.length);
console.log('SIGNATURE_LENGTH', signature.length);
console.log('ROUNDTRIP', validator.validate(signature));
NODE
