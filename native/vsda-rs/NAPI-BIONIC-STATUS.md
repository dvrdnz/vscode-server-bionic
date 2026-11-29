# vsda N-API / Bionic – Implementierungsstand

## Gewählter Umfang

Option **(b)**: N-API-Bindings für das vorhandene Rust-Crate. Der Adapter bildet
nur die native VS-Code-Node-API ab; Hashing, Salt-Auswahl, Signaturbildung und
Validierung bleiben vollständig in `vsda-rs/src/lib.rs`.

## Geänderte Dateien

- `vsda-rs/Cargo.toml`: `rlib` + `cdylib`, Feature `napi`, festgelegte napi-rs-Versionen.
- `vsda-rs/build.rs`: N-API-Link-Konfiguration nur bei aktiviertem Feature.
- `vsda-rs/src/node_api.rs`: Klassen `validator` und `signer` mit synchronen Methoden.
- `vsda-rs/src/lib.rs`: optionales Einbinden des Adapters.
- `vsda-rs/scripts/build-addon.sh`: nativer Build, Ablage als `.node`, ELF-Abhängigkeitsprüfung und Node-Smoke-Test.
- `vsda-rs/README.md`: Build- und Interop-Anleitung.
- `vsda-re/interop-test.js`: korrekte Pfade aus diesem ZIP, optionale N-API-/CLI-Tests und expliziter Skip für das x86-64-C++-Original auf ARM64.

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

## Ausgeführte Prüfungen in dieser Umgebung

- Original C++ x86-64-Modul ließ sich mit Node v22.16.0 laden.
- Original Rust-WASM ließ sich aus `vsda_bg.decrypted.wasm` über die mitgelieferte
  `rust/bundler/vsda.js` initialisieren.
- `node vsda-re/interop-test.js`: **11 PASS, 0 FAIL** für JS-Referenz gegen beide
  Originale.
- Test-Harness mit dem Original-C++-Modul als API-Fixture für den Adapterpfad:
  **23 PASS, 0 FAIL**. Das prüft den Testablauf und die erwartete JS-API, ist
  ausdrücklich **kein** Build-/Runtime-Nachweis des neuen Rust-Addons.
- `VSDA_NATIVE_ORIGINAL=skip node vsda-re/interop-test.js`: **6 PASS, 0 FAIL**
  für den WASM-only-Pfad.
- `node --check vsda-re/interop-test.js` und `sh -n` für das Build-Skript: PASS.
- `LICENSES`: 10/10 byte-identisch mit `art/consts.json`.
- `SALTS`: 10/10 byte-identisch mit `art/consts.json`, inklusive Quotes und Backslashes.

## Nicht bewiesen / offen

- In dieser Ausführungsumgebung sind `rustc` und `cargo` nicht installiert.
  Daher wurde `cargo test`, `cargo build --features napi`, der N-API-Loadtest
  und die Interoperabilität des **neu gebauten Rust-Addons** noch nicht ausgeführt.
- Der mitgelieferte C++-Referenz-Binary ist x86-64 und kann nicht auf Termux
  AArch64/Bionic geladen werden. Der vollständige C++↔WASM↔Addon-Test ist daher
  auf einem x86-64-Linux-Host auszuführen; auf Termux wird das Addon gegen das
  mitgelieferte Rust-WASM getestet.
- Ein erfolgreicher N-API-Build beweist noch keine vollständige VS-Code-
  Remote-SSH-Verbindung. Dafür muss das Addon anschließend in den isolierten
  `server-bionic`-Copy gelegt und die echte Verbindung vom Desktop getestet
  werden.

## Build auf Termux

```bash
cd /pfad/zum/vsda-rs
./scripts/build-addon.sh \
  "$TMPDIR/vscode-node24-probe/server-bionic/node_modules/vsda/build/Release/vsda.node"
```

Interop gegen Rust-WASM auf AArch64/Bionic:

```bash
cd /pfad/zum/vsda-re
VSDA_NATIVE_ORIGINAL=skip \
VSDA_ADDON="$TMPDIR/vscode-node24-probe/server-bionic/node_modules/vsda/build/Release/vsda.node" \
node interop-test.js
```

Der Build schreibt nicht in `~/.vscode-server`. Der beigefügte `Cargo.lock`
enthält inzwischen die festgelegten N-API-Abhängigkeiten (`napi` 3.16.3,
`napi-derive` 3.7.1, `napi-build` 2.7.0 und Transitivabhängigkeiten). Der CI-Build
verwendet deshalb `cargo test --locked` und `cargo build --locked`. Der erste
Termux-CI-Lauf muss diese Annahme noch praktisch bestätigen.
