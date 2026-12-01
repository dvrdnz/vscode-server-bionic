# vsda (Rust-Nachbau)

Rust-Rekonstruktion des `vsda`-Handshake-Protokolls von VS Code (Version
1.148.0), abgeleitet aus den offiziellen Release-Artefakten. Die Rust/WASM-
Interoperabilität ist getestet; ein vollständiger Vergleich mit dem archivierten
C++-Original ist noch nicht nachgewiesen.

Die ergänzende Reverse-Engineering-Methodik lag im lokalen, absichtlich nicht
mitgelieferten Forschungsordner `native/vsda-re/RE-NOTES.md`. Dieser Ordner ist
ignoriert und nicht Bestandteil dieses Archivs.

## Protokoll

```text
create_new_message(original) -> base64(SHA-256(original ‖ zufälliger Salt))   (Länge ≥ 4)
sign(message)                -> "<i1><i2><k>" ‖ base64(SHA-256(
                                     message ‖ LIZENZ[i1] ‖ LIZENZ[i2] ‖ SALZ[k]))
validate(sig, message)       -> bool
```

`i1`, `i2`, `k` ∈ 0..9 stehen als Ziffern in den ersten drei Zeichen der Signatur.
Die Indizes wählen aus den 10 Lizenz- und 10 Salz-Strings (byte-identisch zum
Original in `src/constants.rs`).

## Verwendung

```rust
use vsda::{Validator, Signer};

let mut validator = Validator::new();
let message = validator.create_new_message("some-uuid");

// Server signiert die Nachricht:
let signature = Signer::new().sign(&message);

// Client prüft die Serversignatur:
assert!(validator.validate(&signature));

// Client signiert die Serveranfrage:
let reply = Signer::new().sign("server-data");
```

Der `Validator` merkt sich – wie das Original – genau eine Nachricht; für den
Handshake in `remoteAgentConnection.ts` braucht es daher pro Nachricht einen
Validator.

## CLI

```bash
cargo build --locked --release
./target/release/vsda-cli create 1234
./target/release/vsda-cli sign "<message>"
./target/release/vsda-cli validate "<signature>" "<message>"
```

## Tests

```bash
cargo test --locked # 4 Unit-Tests
node ../vsda-re/interop-test.js   # optionaler lokaler Research-Harness; nicht im Archiv
```

## Hinweise

* Der Salt ist per Definition zufällig; die genaue Zufallsquelle des Originals
  (`rand`/ChaCha12 im WASM, `srand(time+ptr)` im C++) wird bewusst nicht
  nachgebildet – für die Interoperabilität ist sie irrelevant.
* Die Nachbildung nutzt `rand::thread_rng()` und ist damit kryptografisch
  besser als das C++-Original, aber voll kompatibel.
* `LICENSES`/`SALTS` sind Microsofts Lizenztext bzw. dessen Hash-Material; die
  Nutzung ist auf Interoperabilität mit VS Code Server beschränkt.

## Node-API-Addon (Bionic / Termux)

Das optionale Feature `napi` stellt dieselbe synchrone API wie das originale
`vsda.node` bereit:

```js
const { validator, signer } = require('vsda');
const v = new validator();
const message = v.createNewMessage('some-uuid');
const signature = new signer().sign(message);
if (v.validate(signature) !== 'ok') throw new Error('vsda mismatch');
```

Die Implementierung in `src/node_api.rs` ist ausschließlich ein Node-API-Adapter
für `Validator` und `Signer` aus `src/lib.rs`. Sie enthält keine zweite
Kryptografie-Implementierung und benötigt weder `node-gyp` noch C++.

Auf Termux/Bionic direkt auf dem Zielgerät bauen:

```bash
./scripts/build-addon.sh
```

Das erzeugt `target/release/vsda.node`. Für einen isolierten Server-Copy kann
ein abweichendes Ziel angegeben werden:

```bash
./scripts/build-addon.sh \
  "$TMPDIR/vscode-node24-probe/server-bionic/node_modules/vsda/build/Release/vsda.node"
```

Das Original unter `~/.vscode-server` wird dabei nicht verändert.

Der Build aktiviert `napi` nur für das Addon; `cargo test` und die CLI bleiben
weiterhin ohne Node-API-Abhängigkeit ausführbar. NAPI-RS 3.16.3 unterstützt
AArch64 Android und benötigt Rust 1.88 oder neuer. Das Addon verwendet Node-API
8, das von den hier verwendeten Node-Versionen unterstützt wird.

Optionaler lokaler Research-Interop-Test gegen extrahierte Originale und Addon/CLI
(nicht Teil des Git- oder CI-Builds; `native/vsda-re/` muss lokal separat vorhanden sein):

```bash
node ../vsda-re/interop-test.js
```

Auf Termux ist das archivierte C++-Original x86-64 und deshalb nicht ladbar.
Dort kann das Bionic-Addon gegen die Original-Rust-WASM-Implementierung geprüft
werden:

```bash
VSDA_NATIVE_ORIGINAL=skip node ../vsda-re/interop-test.js
```

CI verwendet stattdessen `tests/native/vsda-napi-smoke.cjs`, das ohne diese lokalen
Research-Artefakte N-API und CLI prüft. Für einen vollständigen N-API↔C++↔WASM-Test muss derselbe Quellstand zusätzlich
auf Linux x86-64 als Host-Addon gebaut und gegen das mitgelieferte x86-64-C++-
Original geprüft werden. Der Test überspringt das C++-Original nicht implizit.

### Fehlerdarstellung bei Kurzinput

Der gemeinsame Rust-Kern folgt der Rust-WASM-Variante und liefert bei
`create_new_message()` für Eingaben unter vier Bytes `""`. Das archivierte
Legacy-C++-Addon liefert an seiner Node-API-Grenze in diesem Fall dagegen
`"error"`. `src/node_api.rs` bildet genau diese historische Randsemantik ab;
`sign()` liefert bei Kurzinput in beiden Varianten `""`. Der reguläre
Handshake verwendet UUIDs und liegt nicht in diesem Fehlerfall.
