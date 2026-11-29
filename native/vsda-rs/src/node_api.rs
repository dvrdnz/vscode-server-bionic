//! Node-API adapter for the historical `vsda` native-module surface.
//!
//! The VS Code server loads `require('vsda')` and expects exactly two classes:
//! `validator` (`createNewMessage`, `validate`) and `signer` (`sign`).
//! The protocol implementation remains exclusively in `crate::lib`; this
//! module only translates the synchronous Node-API calls to that Rust API.

use napi_derive::napi;

use crate::{Signer, Validator};

#[napi(js_name = "validator")]
pub struct JsValidator {
    inner: Validator,
}

#[napi]
impl JsValidator {
    #[napi(constructor)]
    pub fn new() -> Self {
        Self {
            inner: Validator::new(),
        }
    }

    /// Keep the original native API's camelCase method name.
    #[napi(js_name = "createNewMessage")]
    pub fn create_new_message(&mut self, original: String) -> String {
        let message = self.inner.create_new_message(&original);
        // The legacy C++ Node addon exposes the short-input failure as the
        // literal "error". The Rust-WASM API exposes the same failure as an
        // empty string. Keep the shared core WASM-compatible and translate
        // only at this legacy Node-API boundary.
        if message.is_empty() {
            "error".to_owned()
        } else {
            message
        }
    }

    /// The original native addon returns the literal strings `ok` and `error`.
    #[napi]
    pub fn validate(&self, signed_message: String) -> String {
        if self.inner.validate(&signed_message) {
            "ok".to_owned()
        } else {
            "error".to_owned()
        }
    }
}

#[napi(js_name = "signer")]
pub struct JsSigner {
    inner: Signer,
}

#[napi]
impl JsSigner {
    #[napi(constructor)]
    pub fn new() -> Self {
        Self {
            inner: Signer::new(),
        }
    }

    #[napi]
    pub fn sign(&self, message: String) -> String {
        self.inner.sign(&message)
    }
}
