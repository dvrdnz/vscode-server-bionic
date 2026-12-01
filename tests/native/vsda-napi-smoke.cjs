'use strict';

const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const path = require('node:path');

const addonPath = process.argv[2];
const cliPath = process.env.VSDA_CLI;
if (!addonPath) throw new Error('usage: node vsda-napi-smoke.cjs <absolute-vsda.node-path>');
if (!cliPath || !path.isAbsolute(cliPath)) throw new Error('VSDA_CLI must be an absolute path to the built vsda-cli');

const addon = require(path.resolve(addonPath));
assert.equal(typeof addon.validator, 'function', 'validator export missing');
assert.equal(typeof addon.signer, 'function', 'signer export missing');

const validator = new addon.validator();
const signer = new addon.signer();
const message = validator.createNewMessage('1234');
assert.equal(typeof message, 'string');
assert.equal(message.length, 44, 'createNewMessage must return a 44-character message');

const signature = signer.sign(message);
assert.equal(signature.length, 47, 'sign must return a 47-character signature');
assert.equal(validator.validate(signature), 'ok', 'N-API signer/validator round trip failed');
assert.equal(validator.validate(signer.sign('different-message')), 'error', 'foreign message accepted');
const tampered = signature.slice(0, 46) + (signature[46] === 'A' ? 'B' : 'A');
assert.equal(validator.validate(tampered), 'error', 'tampered signature accepted');
assert.equal(new addon.validator().createNewMessage('abc'), 'error', 'short input must match native API error');
assert.equal(signer.sign('abc'), '', 'short input signature must be empty');

const cliSign = (...args) => execFileSync(cliPath, args, { encoding: 'utf8' }).trim();
const cliSignature = cliSign('sign', message);
assert.equal(validator.validate(cliSignature), 'ok', 'N-API validator rejected Rust CLI signature');
assert.equal(cliSign('validate', signature, message), 'ok', 'Rust CLI rejected N-API signature');
assert.equal(cliSign('validate', tampered, message), 'error', 'Rust CLI accepted tampered signature');

process.stdout.write('PASS: vsda N-API exports, message/signature lengths, round trips, tamper rejection, short-input behavior and CLI interoperability\n');
