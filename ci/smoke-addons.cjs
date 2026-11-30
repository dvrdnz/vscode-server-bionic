'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createRequire } = require('node:module');
const serverRequire = createRequire(
  path.join(process.cwd(), 'package.json')
);
const pty = serverRequire('node-pty');
const parcel = serverRequire('@parcel/watcher');
const watchdog = serverRequire('@vscode/native-watchdog');
const sqlite3 = serverRequire('@vscode/sqlite3');
const spdlog = serverRequire('@vscode/spdlog');
const vsda = serverRequire('vsda');
// Requiring kerberos loads the addon and resolves its dynamic dependencies.
// The addon links the MIT krb5 libraries, so a successful require proves that
// the Termux prefix provides libgssapi_krb5.so.2 and libkrb5.so.3 and that the
// loader can bind them under Bionic.
const kerberos = serverRequire('kerberos');

async function main() {
  assert.equal(typeof parcel.subscribe, 'function', 'parcel subscribe export');
  assert.notEqual(watchdog, undefined, 'watchdog module loads');
  assert.notEqual(spdlog, undefined, 'spdlog module loads');
  assert.equal(typeof kerberos.initializeClient, 'function', 'kerberos exports');

  await new Promise((resolve, reject) => {
    const db = new sqlite3.Database(':memory:', (openError) => {
      if (openError) return reject(openError);
      db.get('SELECT 41 + 1 AS answer', (queryError, row) => {
        if (queryError) return reject(queryError);
        try { assert.equal(row.answer, 42); }
        catch (e) { return reject(e); }
        db.close((closeError) => closeError ? reject(closeError) : resolve());
      });
    });
  });

  const validator = new vsda.validator();
  const message = validator.createNewMessage('1234');
  const signature = new vsda.signer().sign(message);
  assert.equal(message.length, 44);
  assert.equal(signature.length, 47);
  assert.equal(validator.validate(signature), 'ok');

  const watchRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'vscode-bionic-watch-'));
  let subscription;
  let timer;
  try {
    let resolveEvent;
    let rejectEvent;
    const eventSeen = new Promise((resolve, reject) => {
      resolveEvent = resolve;
      rejectEvent = reject;
      timer = setTimeout(() => reject(new Error('parcel watcher smoke timeout')), 10000);
    });
    subscription = await parcel.subscribe(watchRoot, (error, events) => {
      if (error) return rejectEvent(error);
      if (events.some((event) => event.path.endsWith('watch-probe.txt'))) resolveEvent();
    });
    fs.writeFileSync(path.join(watchRoot, 'watch-probe.txt'), 'BIONIC_WATCH_OK');
    await eventSeen;
    clearTimeout(timer);
  } finally {
    if (timer) clearTimeout(timer);
    if (subscription) await subscription.unsubscribe();
    fs.rmSync(watchRoot, { recursive: true, force: true });
  }

  await new Promise((resolve, reject) => {
    const child = pty.spawn('sh', ['-c', 'printf BIONIC_PTY_OK'], {
      name: 'xterm-color', cols: 80, rows: 24, cwd: os.tmpdir(), env: process.env
    });
    let output = '';
    const timer = setTimeout(() => { child.kill(); reject(new Error('node-pty smoke timeout')); }, 10000);
    child.onData((data) => { output += data; });
    child.onExit(({ exitCode, signal }) => {
      clearTimeout(timer);
      if (exitCode !== 0 || signal !== 0 || !output.includes('BIONIC_PTY_OK')) {
        reject(new Error(`node-pty smoke failed: exit=${exitCode} signal=${signal} output=${JSON.stringify(output)}`));
      } else resolve();
    });
  });
  console.log('ADDON_SMOKE_OK node-pty parcel-watcher native-watchdog sqlite3 spdlog vsda kerberos');
}

main().catch((error) => { console.error(error); process.exitCode = 1; });
