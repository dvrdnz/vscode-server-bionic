/**
 * vsda – rekonstruierte Referenzimplementierung (JavaScript)
 *
 * Algorithmus vollständig aus den offiziellen VS-Code-1.148.0-Artefakten
 * zurückgebaut und gegen das Original (natives C++-Modul + entschlüsseltes
 * Rust-WASM) verifiziert.
 *
 * Protokoll:
 *   createNewMessage(original) -> base64(SHA-256(original + zufälliges Salt))
 *        (Mindestlänge 4 Zeichen, sonst leerer String)
 *   sign(msg)                  -> "<i1><i2><k>" + base64(SHA-256(msg + LIZENZ[i1] + LIZENZ[i2] + SALZ[k]))
 *        (i1, i2, k ∈ 0..9, zufällig gewählt)
 *   validate(sig)              -> "ok" | "error"
 *        (die 3 führenden Ziffern wählen Lizenz- und Salzindex; Digest neu berechnen und vergleichen)
 *
 * Die 10 Lizenz- und 10 Salz-Strings sind byteweise aus dem Original extrahiert.
 */
'use strict';

const crypto = require('crypto');
const constants = require('./art/consts.json');

const LICENSES = constants.licenses;
const SALTS = constants.salts;

const MIN_INPUT_LEN = 4;
const SALT_MAX_LEN = 50; // rand() % 50
const SALT_CHARS = 93;   // Zeichen 33..125

function sha256Base64(input) {
  return crypto.createHash('sha256').update(input, 'latin1').digest('base64');
}

/** Erzeugt die gesalzene Nachricht. Der Salt wird – wie im Original – angehängt. */
function createNewMessage(original) {
  if (original.length < MIN_INPUT_LEN) {
    return '';
  }
  const saltLen = crypto.randomInt(SALT_MAX_LEN);
  let salted = original;
  for (let i = 0; i < saltLen; i++) {
    salted += String.fromCharCode(33 + crypto.randomInt(SALT_CHARS));
  }
  return sha256Base64(salted);
}

/** Signiert eine bereits gesalzene Nachricht. */
function sign(message) {
  if (message.length < MIN_INPUT_LEN) {
    return '';
  }
  const i1 = crypto.randomInt(LICENSES.length);
  const i2 = crypto.randomInt(LICENSES.length);
  const k = crypto.randomInt(SALTS.length);
  const digestInput = message + LICENSES[i1] + LICENSES[i2] + SALTS[k];
  return `${i1}${i2}${k}` + sha256Base64(digestInput);
}

/** Prüft eine Signatur gegen die gespeicherte Nachricht. */
function validate(signedMessage, message) {
  if (signedMessage.length < MIN_INPUT_LEN || message.length < MIN_INPUT_LEN) {
    return 'error';
  }
  const prefix = signedMessage.slice(0, 3);
  if (!/^\d{3}$/.test(prefix)) {
    return 'error';
  }
  const i1 = Number(prefix[0]);
  const i2 = Number(prefix[1]);
  const k = Number(prefix[2]);
  let digest;
  try {
    digest = Buffer.from(signedMessage.slice(3), 'base64');
  } catch {
    return 'error';
  }
  if (digest.length !== 32) {
    return 'error';
  }
  const expected = crypto.createHash('sha256')
    .update(message + LICENSES[i1] + LICENSES[i2] + SALTS[k], 'latin1')
    .digest();
  return expected.equals(digest) ? 'ok' : 'error';
}

/** Zustandsbehafteter Validator – spiegelt die Semantik des Originals. */
class validator {
  constructor() {
    this._message = '';
  }
  createNewMessage(original) {
    this._message = createNewMessage(original);
    return this._message;
  }
  validate(signedMessage) {
    return validate(signedMessage, this._message);
  }
}

class signer {
  sign(message) {
    return sign(message);
  }
}

module.exports = { createNewMessage, sign, validate, validator, signer, LICENSES, SALTS };
