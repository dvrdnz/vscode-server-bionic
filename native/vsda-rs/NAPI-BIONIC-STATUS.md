# vsda N-API / Bionic – Implementierungsstand

## Gewählter Umfang

Option **(b)**: N-API-Bindings für das vorhandene Rust-Crate. Der Adapter bildet
nur die native VS-Code-Node-API ab; Hashing, Salt-Auswahl, Signaturbildung und
Validierung bleiben vollständig in `vsda-rs/src/lib.rs`.

## API-Abbildung

| Node-API | Rust |
|---|---|
| `new validator()` | `Validator::new()` |
| `validator.createNewMessage(original)` | `Validator::create_new_message()` |
| `validator.validate(signature)` | `"ok"` / `"error"` aus `Validator::validate()` |
| `new signer()` | `Signer::new()` |
| `signer.sign(message)` | `Signer::sign()` |

Der gemeinsame Rust-Kern folgt dem Rust-WASM-Verhalten für Kurzinput (`""`).
Das archivierte Legacy-C++-Addon gibt bei `validator.createNewMessage("abc")`
`"error"` zurück. Diese Differenz wird ausschließlich an der N-API-Grenze
übersetzt; `signer.sign("abc")` bleibt `""`.

## Nachgewiesene Build- und Laufzeitergebnisse

Auf Termux AArch64/Bionic wurde nach Korrektur des Rust-Standardbibliothek-
Pakets (`rust-std-aarch64-linux-android` 1.100.0-1) Folgendes ausgeführt:

- `cargo test --locked`: **4 passed, 0 failed**.
- `cargo build --locked --release --bin vsda-cli`: erfolgreich.
- `cargo check --locked --features napi --lib`: erfolgreich.
- `cargo build --locked --release --features napi --lib`: erfolgreich.
- Das erzeugte `vsda.node` ist ELF64 AArch64, Android API 24, NDK r30.
- SHA-256: `7fd0cfbfc33360052c11ab961158db730a868e75f109cd0229a87e202e55501b`.
- `VSDA_NATIVE_ORIGINAL=skip node native/vsda-re/interop-test.js`:
  **18 PASS, 0 FAIL** (die tatsächliche Ausführung verwendete den im Build
  ausgegebenen Addon-Pfad). Dieser Harness ist lokale Research-Evidenz und
  bleibt außerhalb des Git-Commits.
- Der CI-Build verwendet stattdessen den versionierten, selbstständigen Test
  `tests/native/vsda-napi-smoke.cjs`; er benötigt keine WASM-/C++-Artefakte aus
  `native/vsda-re/` und prüft N-API/CLI-Roundtrips sowie Fehlerfälle.

Der C++-Originalvergleich war ausdrücklich übersprungen. Die 18 erfolgreichen
Tests belegen die Rust-N-API/WASM-Interop-Prüfungen, nicht die Gleichheit zum
C++-Original.

## Noch offen

- Der vollständige Assembly-Lauf wurde nach der separaten erfolgreichen
  Rust-Korrektur noch nicht erneut von Anfang bis Ende ausgeführt.
- Das Rust-Addon wurde noch nicht durch einen vollständig erfolgreichen
  `.deb`-Build installiert und im gepackten Server getestet.
- C++-Original-Interop muss auf einem kompatiblen x86-64-System separat
  geprüft werden.
- Der endgültige Rust-Addon-Output-Hash muss nach dem vollständigen CI-Build
  gegen den Manifest-Hash abgeglichen und freigegeben werden.
