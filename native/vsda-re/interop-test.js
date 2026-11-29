/**
 * Interoperabilitäts-Test für vsda 1.4.4 / VS Code 1.148.0.
 *
 * Prüft die JS-Referenz und optional den Rust-CLI-/N-API-Build gegen beide
 * Originalimplementierungen aus dem Release-Paket:
 *   - natives C++-Modul (vsda.node)
 *   - Rust-WASM (vsda_bg.wasm)
 *
 * Optional können Pfade über VSDA_NATIVE_ORIGINAL, VSDA_WASM_GLUE,
 * VSDA_WASM_BINARY und VSDA_ADDON überschrieben werden.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const { pathToFileURL } = require('url');
const { execFileSync } = require('child_process');
const ref = require('./vsda-ref.js');

const ROOT = __dirname;
const RS_ROOT = path.resolve(ROOT, '../vsda-rs');
const CARGO_TARGET_DIR = process.env.CARGO_TARGET_DIR || path.join(RS_ROOT, 'target');
const SERVER_VSDA = path.join(
  ROOT,
  'art/server/vscode-server-linux-x64/node_modules/vsda'
);
const WASM = process.env.VSDA_WASM_BINARY || path.join(ROOT, 'art/vsda_bg.decrypted.wasm');
const GLUE = process.env.VSDA_WASM_GLUE || path.join(SERVER_VSDA, 'rust/bundler/vsda.js');
const NATIVE_DISABLED = process.env.VSDA_NATIVE_ORIGINAL === 'skip';
const NATIVE = process.env.VSDA_NATIVE_ORIGINAL || path.join(SERVER_VSDA, 'build/Release/vsda.node');
const ADDON = process.env.VSDA_ADDON || path.join(CARGO_TARGET_DIR, 'release/vsda.node');
const CLI = path.join(CARGO_TARGET_DIR, 'release/vsda-cli');

let failures = 0;
let passes = 0;
function check(name, cond, extra = '') {
  const mark = cond ? 'PASS' : 'FAIL';
  if (cond) passes++;
  else failures++;
  console.log(`  [${mark}] ${name}${extra ? '  ' + extra : ''}`);
}

function loadNativeOriginal() {
  if (NATIVE_DISABLED) {
    console.log(`C++-Original explizit deaktiviert (VSDA_NATIVE_ORIGINAL=skip)`);
    return null;
  }
  if (!fs.existsSync(NATIVE)) {
    throw new Error(`C++ original not found: ${NATIVE}`);
  }
  return require(NATIVE);
}

async function loadWasmOriginal() {
  if (!fs.existsSync(WASM)) throw new Error(`Decrypted WASM not found: ${WASM}`);
  if (!fs.existsSync(GLUE)) throw new Error(`WASM glue not found: ${GLUE}`);
  const module = await import(pathToFileURL(GLUE).href);
  await module.default(fs.readFileSync(WASM));
  return module;
}

function checkOriginalInterop(cpp, wasm) {
  console.log('\n=== 1. JS-Referenz gegen beide Originale ===');

  if (cpp) {
    const cppV = new cpp.validator();
    const cppMsg = cppV.createNewMessage('1234');
    const jsSigForCpp = ref.sign(cppMsg);
    check('C++-Validator akzeptiert JS-Signatur', cppV.validate(jsSigForCpp) === 'ok');
    const cppSig = new cpp.signer().sign(cppMsg);
    check('JS validiert C++-Signatur', ref.validate(cppSig, cppMsg) === 'ok');
    check('C++-Native-API meldet Kurzinput mit error',
      new cpp.validator().createNewMessage('abc') === 'error');
    check('fremde Nachricht wird abgelehnt', ref.validate(cppSig, 'X'.repeat(44)) === 'error');
    check('manipulierte Signatur wird abgelehnt',
      ref.validate(cppSig.slice(0, 46) + (cppSig[46] === 'A' ? 'B' : 'A'), cppMsg) === 'error');
  } else {
    console.log('  [SKIP] C++-Interop (Original-Binary nicht auf dieser Architektur verfügbar)');
  }

  const wasmV = new wasm.validator();
  const wasmMsg = wasmV.createNewMessage('1234');
  const jsSigForWasm = ref.sign(wasmMsg);
  check('WASM-Validator akzeptiert JS-Signatur', wasmV.validate(jsSigForWasm) === 'ok');

  const wasmSig = new wasm.signer().sign(wasmMsg);
  check('JS validiert WASM-Signatur', ref.validate(wasmSig, wasmMsg) === 'ok');

  check('Kurzinput (<4) ergibt leere Nachricht', ref.createNewMessage('abc') === '');
  check('Kurzinput (<4) ergibt leere Signatur', ref.sign('abc') === '');
  check('Nachricht hat 44 Zeichen', ref.createNewMessage('1234').length === 44);
  check('Signatur hat 47 Zeichen', ref.sign(wasmMsg).length === 47);

  return { cpp, wasm };
}

function checkNapiInterop(cpp, wasm) {
  if (!fs.existsSync(ADDON)) {
    console.log(`\n=== N-API-Addon ===\n  [SKIP] Nicht gebaut: ${ADDON}`);
    return;
  }

  console.log('\n=== 2. Rust-N-API-Addon gegen beide Originale ===');
  const addon = require(ADDON);
  check('Addon exportiert validator und signer',
    typeof addon.validator === 'function' && typeof addon.signer === 'function');

  if (cpp) {
    const cppV = new cpp.validator();
    const cppMsg = cppV.createNewMessage('1234');
    const napiSigForCpp = new addon.signer().sign(cppMsg);
    check('C++-Validator akzeptiert N-API-Signatur', cppV.validate(napiSigForCpp) === 'ok');
  } else {
    console.log('  [SKIP] C++-Interop des Addons (Original-Binary nicht auf dieser Architektur verfügbar)');
  }

  const wasmV = new wasm.validator();
  const wasmMsg = wasmV.createNewMessage('1234');
  const napiSigForWasm = new addon.signer().sign(wasmMsg);
  check('WASM-Validator akzeptiert N-API-Signatur', wasmV.validate(napiSigForWasm) === 'ok');

  const napiV = new addon.validator();
  const napiMsg = napiV.createNewMessage('1234');
  const napiSigner = new addon.signer();
  const napiSelfSig = napiSigner.sign(napiMsg);
  check('N-API erzeugt 44-Zeichen-Nachricht', napiMsg.length === 44);
  check('N-API erzeugt 47-Zeichen-Signatur', napiSelfSig.length === 47);
  check('N-API Signer/Validator Roundtrip', napiV.validate(napiSelfSig) === 'ok');
  if (cpp) {
    const cppSig = new cpp.signer().sign(napiMsg);
    check('N-API-Validator akzeptiert C++-Signatur', napiV.validate(cppSig) === 'ok');
  }
  const wasmSig = new wasm.signer().sign(napiMsg);
  check('N-API-Validator akzeptiert WASM-Signatur', napiV.validate(wasmSig) === 'ok');
  check('N-API-Validator lehnt falsche Nachricht ab',
    napiV.validate(napiSigner.sign('different-message')) === 'error');
  const tampered = napiSelfSig.slice(0, 46) + (napiSelfSig[46] === 'A' ? 'B' : 'A');
  check('N-API-Validator lehnt manipulierte Signatur ab', napiV.validate(tampered) === 'error');
  check('N-API-Kurzinput entspricht C++-API (error)',
    new addon.validator().createNewMessage('abc') === 'error');
  check('N-API-Kurzinput ergibt leere Signatur', new addon.signer().sign('abc') === '');
}

function checkRustCli(cpp, wasm) {
  if (!fs.existsSync(CLI)) {
    console.log(`\n=== Rust-CLI ===\n  [SKIP] Nicht gebaut: ${CLI}`);
    return;
  }

  console.log('\n=== 3. Rust-CLI gegen beide Originale ===');
  const cli = (...args) => execFileSync(CLI, args, { encoding: 'utf8' }).trim();
  const wasmV = new wasm.validator();
  const wasmMsg = wasmV.createNewMessage('1234');
  const rustSigForWasm = cli('sign', wasmMsg);
  check('WASM-Validator akzeptiert CLI-Signatur', wasmV.validate(rustSigForWasm) === 'ok');
  check('CLI validiert WASM-Signatur', cli('validate', new wasm.signer().sign(wasmMsg), wasmMsg) === 'ok');
  if (cpp) {
    const cppV = new cpp.validator();
    const cppMsg = cppV.createNewMessage('1234');
    const rustSigForCpp = cli('sign', cppMsg);
    check('C++-Validator akzeptiert CLI-Signatur', cppV.validate(rustSigForCpp) === 'ok');
    check('CLI validiert C++-Signatur', cli('validate', new cpp.signer().sign(cppMsg), cppMsg) === 'ok');
  }
}

(async () => {
  const cpp = loadNativeOriginal();
  const wasm = await loadWasmOriginal();
  checkOriginalInterop(cpp, wasm);
  checkNapiInterop(cpp, wasm);
  checkRustCli(cpp, wasm);

  console.log(`\nErgebnis: ${passes} PASS, ${failures} FAIL`);
  console.log(failures === 0 ? 'ALLE AUSGEFÜHRTEN TESTS BESTANDEN' : 'TESTS FEHLGESCHLAGEN');
  process.exitCode = failures === 0 ? 0 : 1;
})().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
