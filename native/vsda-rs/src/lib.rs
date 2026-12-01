//! `vsda` – Rekonstruktion des VS-Code-Handshake-Protokolls.
//!
//! Das Protokoll wurde aus den offiziellen VS-Code-1.148.0-Artefakten
//! rekonstruiert. Die Rust/WASM-Interoperabilität wurde geprüft; ein erneuter
//! Vergleich mit dem C++-Original (`vsda.node`) ist für AArch64 ausdrücklich
//! noch nicht belegt.
//!
//! # Protokoll
//!
//! * `create_new_message(original)` – hängt einen zufälligen Salt an `original`
//!   (0..49 Zeichen aus dem Bereich 33..125) und liefert
//!   `base64(SHA-256(original || salt))`. Eingaben kürzer als 4 Zeichen ergeben
//!   einen leeren String.
//!
//! * `sign(message)` – wählt zufällig zwei Lizenz-Indizes `i1`, `i2` und einen
//!   Salz-Index `k` (je 0..9) und liefert
//!   `"<i1><i2><k>" || base64(SHA-256(message || LIZENZEN[i1] || LIZENZEN[i2] || SALZE[k]))`.
//!
//! * `validate(signed_message)` – liest `i1`, `i2`, `k` aus den drei führenden
//!   Ziffern, berechnet den Digest neu und vergleicht ihn.
//!
//! # Wichtig
//!
//! Der Salt in `create_new_message` ist per Definition zufällig; die genaue
//! Zufallsquelle des Originals (die ChaCha12-Streams aus `rand`/`rand_chacha`)
//! wird bewusst *nicht* nachgebildet – für die Interoperabilität ist sie
//! irrelevant, weil nur der resultierende Digest übertragen wird.

use base64::Engine;
use rand::Rng;
use sha2::{Digest, Sha256};

mod constants;
pub use constants::{LICENSES, SALTS};

/// Mindestlänge der Eingabe (Original: `size < 4` -> Fehler).
pub const MIN_INPUT_LEN: usize = 4;
/// Maximale Länge des angehängten Salts (Original: `rand() % 50`).
const SALT_MAX_LEN: usize = 50;
/// Anzahl der möglichen Salt-Zeichen (Original: `33 + rand() % 93`).
const SALT_CHARS: u8 = 93;

fn b64() -> base64::engine::general_purpose::GeneralPurpose {
    base64::engine::general_purpose::STANDARD
}

/// SHA-256 über beliebige Bytes.
pub fn sha256(data: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(data);
    let out = hasher.finalize();
    let mut buf = [0u8; 32];
    buf.copy_from_slice(&out);
    buf
}

/// SHA-256, base64-kodiert.
pub fn sha256_base64(data: &[u8]) -> String {
    b64().encode(sha256(data))
}

/// Erzeugt eine gesalzene Nachricht – Basis für den Handshake.
pub fn create_new_message(original: &str) -> String {
    if original.len() < MIN_INPUT_LEN {
        return String::new();
    }
    let mut rng = rand::thread_rng();
    let salt_len = rng.gen_range(0..SALT_MAX_LEN);
    let mut salted = Vec::with_capacity(original.len() + salt_len);
    salted.extend_from_slice(original.as_bytes());
    for _ in 0..salt_len {
        salted.push(33 + rng.gen_range(0..SALT_CHARS));
    }
    sha256_base64(&salted)
}

/// Signiert eine gesalzene Nachricht.
pub fn sign(message: &str) -> String {
    if message.len() < MIN_INPUT_LEN {
        return String::new();
    }
    let mut rng = rand::thread_rng();
    let i1 = rng.gen_range(0..LICENSES.len());
    let i2 = rng.gen_range(0..LICENSES.len());
    let k = rng.gen_range(0..SALTS.len());
    sign_with(message, i1, i2, k)
}

/// Signiert mit fest vorgegebenen Indizes (deterministisch, für Tests).
pub fn sign_with(message: &str, i1: usize, i2: usize, k: usize) -> String {
    let mut buf = Vec::new();
    buf.extend_from_slice(message.as_bytes());
    buf.extend_from_slice(LICENSES[i1].as_bytes());
    buf.extend_from_slice(LICENSES[i2].as_bytes());
    buf.extend_from_slice(SALTS[k].as_bytes());
    format!("{}{}{}{}", i1, i2, k, sha256_base64(&buf))
}

/// Prüft eine Signatur gegen eine bekannte Nachricht.
pub fn validate(signed_message: &str, message: &str) -> bool {
    if signed_message.len() < MIN_INPUT_LEN || message.len() < MIN_INPUT_LEN {
        return false;
    }
    let bytes = signed_message.as_bytes();
    if !bytes[..3].iter().all(|b| b.is_ascii_digit()) {
        return false;
    }
    let i1 = (bytes[0] - b'0') as usize;
    let i2 = (bytes[1] - b'0') as usize;
    let k = (bytes[2] - b'0') as usize;
    let digest = match b64().decode(&signed_message[3..]) {
        Ok(d) => d,
        Err(_) => return false,
    };
    if digest.len() != 32 {
        return false;
    }
    let mut buf = Vec::new();
    buf.extend_from_slice(message.as_bytes());
    buf.extend_from_slice(LICENSES[i1].as_bytes());
    buf.extend_from_slice(LICENSES[i2].as_bytes());
    buf.extend_from_slice(SALTS[k].as_bytes());
    sha256(&buf)[..] == digest[..]
}

/// Zustandsbehafteter Validator – spiegelt die Semantik des Originals
/// (je Validator genau eine gespeicherte Nachricht).
#[derive(Default)]
pub struct Validator {
    message: String,
}

impl Validator {
    pub fn new() -> Self {
        Self { message: String::new() }
    }

    /// Erzeugt und merkt sich die gesalzene Nachricht.
    pub fn create_new_message(&mut self, original: &str) -> String {
        self.message = create_new_message(original);
        self.message.clone()
    }

    /// Prüft eine Signatur gegen die zuletzt erzeugte Nachricht.
    pub fn validate(&self, signed_message: &str) -> bool {
        validate(signed_message, &self.message)
    }

    /// Die zuletzt erzeugte Nachricht.
    pub fn message(&self) -> &str {
        &self.message
    }
}

/// Signierer – zustandslos.
pub struct Signer;

impl Signer {
    pub fn new() -> Self {
        Signer
    }

    pub fn sign(&self, message: &str) -> String {
        sign(message)
    }
}

impl Default for Signer {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sign_is_verifiable() {
        let mut v = Validator::new();
        let msg = v.create_new_message("1234");
        assert_eq!(msg.len(), 44);
        let sig = sign(&msg);
        assert_eq!(sig.len(), 47);
        assert!(v.validate(&sig));
    }

    #[test]
    fn tampered_signature_fails() {
        let mut v = Validator::new();
        let msg = v.create_new_message("1234");
        let mut sig = sign(&msg);
        sig.pop();
        sig.push('A');
        assert!(!v.validate(&sig));
    }

    #[test]
    fn short_input_is_rejected() {
        assert_eq!(create_new_message("abc"), "");
        assert_eq!(sign("abc"), "");
    }

    #[test]
    fn fixed_index_signature_is_deterministic() {
        let msg = "TkeB6yM1663L+HKTaqxsTGJqSuGkPRehXhIBluY9oyE=";
        let a = sign_with(msg, 1, 2, 3);
        let b = sign_with(msg, 1, 2, 3);
        assert_eq!(a, b);
        assert!(validate(&a, msg));
    }
}

#[cfg(feature = "napi")]
mod node_api;
