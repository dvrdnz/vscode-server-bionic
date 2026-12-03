'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const Module = require('node:module');
const { pathToFileURL } = require('node:url');
const originalLoad = Module._load;
const originalWarn = console.warn;
const nativeCalls = [];
const warnings = [];
let nativeUnsubscribes = 0;
let delayedNativeResolve;
let delayedNativeCallback;
let delayedNativeUnsubscribes = 0;

process.env.BIONIC_WATCHER_POLL_INTERVAL_MS = '250';
console.warn = (...args) => warnings.push(args);

const enospc = () => Object.assign(new Error('inotify watch limit reached: No space left on device'), {
  code: 'ENOSPC', errno: -28
});
const nativeWatcher = {
  async subscribe(dir, callback) {
    nativeCalls.push(dir);
    if (dir.endsWith('-unsubscribe-race')) {
      delayedNativeCallback = callback;
      return new Promise((resolve) => { delayedNativeResolve = resolve; });
    }
    if (dir.includes('bionic-watcher-reject-')) throw enospc();
    if (dir.includes('bionic-watcher-callback-') && !dir.endsWith('-callback-permission')) {
      setTimeout(() => callback(enospc(), []), 50);
      return { async unsubscribe() { nativeUnsubscribes += 1; } };
    }
    if (dir.endsWith('-permission') && !dir.endsWith('-callback-permission')) {
      throw Object.assign(new Error('permission denied'), { code: 'EACCES' });
    }
    if (dir.endsWith('-callback-permission')) {
      setTimeout(() => callback(Object.assign(new Error('permission denied'), { code: 'EACCES' }), []), 50);
      return { async unsubscribe() { nativeUnsubscribes += 1; } };
    }
    return { async unsubscribe() { nativeUnsubscribes += 1; } };
  },
  async unsubscribe() {}
};

function mockPicomatch(pattern) {
  if (pattern === 'node_modules/**') {
    return (value) => value === 'node_modules/' || value.startsWith('node_modules/');
  }
  return (value) => value === pattern;
}

Module._load = function mockedLoad(request, parent, isMain) {
  if (request === '@parcel/watcher') return nativeWatcher;
  if (request === 'picomatch') return mockPicomatch;
  return Reflect.apply(originalLoad, this, [request, parent, isMain]);
};

require('../../runtime/bionic-watcher-fallback.cjs');
const watcher = require('@parcel/watcher');

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function waitForEvent(events, predicate, description, timeout = 5000) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    const found = events.find(predicate);
    if (found) return found;
    await sleep(50);
  }
  throw new Error(`Timed out waiting for watcher event: ${description}; received=${JSON.stringify(events)}`);
}

async function main() {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), 'bionic-watcher-reject-'));
  const events = [];
  await fs.mkdir(path.join(root, 'node_modules'));
  await fs.writeFile(path.join(root, 'existing.txt'), 'baseline');
  const callback = (error, batch) => {
    if (error) throw error;
    events.push(...batch);
  };
  const subscription = await watcher.subscribe(root, callback, { ignore: ['node_modules/**'] });
  await fs.writeFile(path.join(root, 'new.txt'), 'one');
  await waitForEvent(events, (event) => event.type === 'create' && event.path.endsWith('/new.txt'), 'create');
  await fs.writeFile(path.join(root, 'new.txt'), 'two-two');
  await waitForEvent(events, (event) => event.type === 'update' && event.path.endsWith('/new.txt'), 'update');
  await fs.unlink(path.join(root, 'new.txt'));
  await waitForEvent(events, (event) => event.type === 'delete' && event.path.endsWith('/new.txt'), 'delete');
  await fs.writeFile(path.join(root, 'node_modules', 'ignored.txt'), 'ignored');
  await sleep(600);
  assert.equal(events.some((event) => event.path.includes('/node_modules/')), false, 'ignored subtree must not emit events');
  await watcher.unsubscribe(root, callback);
  await fs.writeFile(path.join(root, 'after-unsubscribe.txt'), 'ignored after close');
  const countAfterUnsubscribe = events.length;
  await sleep(600);
  assert.equal(events.length, countAfterUnsubscribe, 'legacy unsubscribe must stop polling');
  await fs.rm(root, { recursive: true, force: true });

  const callbackRoot = await fs.mkdtemp(path.join(os.tmpdir(), 'bionic-watcher-callback-'));
  const callbackEvents = [];
  const callbackHandler = (error, batch) => {
    if (error) throw error;
    callbackEvents.push(...batch);
  };
  const callbackSubscription = await watcher.subscribe(callbackRoot, callbackHandler);
  await sleep(150);
  await fs.writeFile(path.join(callbackRoot, 'after-fallback.txt'), 'created');
  await waitForEvent(callbackEvents, (event) => event.type === 'create' && event.path.endsWith('/after-fallback.txt'), 'asynchronous ENOSPC fallback');
  await callbackSubscription.unsubscribe();
  await fs.rm(callbackRoot, { recursive: true, force: true });

  await assert.rejects(
    watcher.subscribe('/tmp/bionic-watcher-permission', () => {}),
    (error) => error.code === 'EACCES'
  );
  const callbackPermission = [];
  const callbackPermissionHandler = (error) => callbackPermission.push(error && error.code);
  const permissionSubscription = await watcher.subscribe('/tmp/bionic-watcher-callback-permission', callbackPermissionHandler);
  await sleep(100);
  assert.deepEqual(callbackPermission, ['EACCES'], 'unrelated asynchronous errors must be forwarded');
  await watcher.unsubscribe('/tmp/bionic-watcher-callback-permission', callbackPermissionHandler);
  await permissionSubscription.unsubscribe();

  const raceEvents = [];
  const raceRoot = '/tmp/bionic-watcher-unsubscribe-race';
  const raceCallback = (error, batch) => {
    if (error) throw error;
    raceEvents.push(...batch);
  };
  const pendingRaceSubscription = watcher.subscribe(raceRoot, raceCallback);
  await sleep(0);
  assert.equal(typeof delayedNativeResolve, 'function', 'native subscribe must be pending for the race test');
  await watcher.unsubscribe(raceRoot, raceCallback);
  delayedNativeResolve({
    async unsubscribe() { delayedNativeUnsubscribes += 1; }
  });
  await pendingRaceSubscription;
  delayedNativeCallback(null, [{ type: 'create', path: `${raceRoot}/late.txt` }]);
  assert.equal(delayedNativeUnsubscribes, 1, 'native handle resolving after unsubscribe must be immediately released');
  assert.deepEqual(raceEvents, [], 'native callbacks after unsubscribe must be ignored');

  // The VS Code server imports the watcher from an ES module. Node loads the
  // package by its absolute file name in that case, so the shim has to
  // recognise the path and has to patch module.exports in place. A hook that
  // returns a different object is ignored by the ES module importer.
  const esmTree = await fs.mkdtemp(path.join(os.tmpdir(), 'bionic-watcher-esm-tree-'));
  const esmPackage = path.join(esmTree, 'node_modules', '@parcel', 'watcher');
  await fs.mkdir(esmPackage, { recursive: true });
  await fs.writeFile(
    path.join(esmPackage, 'package.json'),
    JSON.stringify({ name: '@parcel/watcher', version: '0.0.0', main: 'index.js' })
  );
  await fs.writeFile(path.join(esmPackage, 'index.js'), [
    'async function nativeSubscribe(dir, callback) {',
    "  if (dir.includes('bionic-watcher-esm-workspace-')) throw Object.assign(new Error('inotify watch limit reached: No space left on device'), { code: 'ENOSPC', errno: -28 });",
    '  return { async unsubscribe() {} };',
    '}',
    'module.exports.subscribe = nativeSubscribe;',
    'module.exports.nativeSubscribe = nativeSubscribe;',
    'module.exports.unsubscribe = async () => {};',
    ''
  ].join('\n'));
  const esmNamespace = await import(pathToFileURL(path.join(esmPackage, 'index.js')).href);
  assert.notEqual(
    esmNamespace.default.subscribe,
    esmNamespace.default.nativeSubscribe,
    'the ES module importer must see the patched subscribe function'
  );
  const esmWorkspace = await fs.mkdtemp(path.join(os.tmpdir(), 'bionic-watcher-esm-workspace-'));
  const esmEvents = [];
  const esmHandler = (error, batch) => {
    if (error) throw error;
    esmEvents.push(...batch);
  };
  const esmSubscription = await esmNamespace.default.subscribe(esmWorkspace, esmHandler);
  await fs.writeFile(path.join(esmWorkspace, 'after-fallback.txt'), 'created');
  await waitForEvent(esmEvents, (event) => event.type === 'create' && event.path.endsWith('/after-fallback.txt'), 'ES module import fallback');
  await esmSubscription.unsubscribe();
  await fs.rm(esmWorkspace, { recursive: true, force: true });
  await fs.rm(esmTree, { recursive: true, force: true });

  assert.equal(warnings.length, 1, 'polling fallback activation must be visible in the server log');
  assert.equal(nativeUnsubscribes, 2, 'native subscriptions must be released when switching or unsubscribing');
  assert.deepEqual(nativeCalls, [
    root,
    callbackRoot,
    '/tmp/bionic-watcher-permission',
    '/tmp/bionic-watcher-callback-permission',
    raceRoot
  ]);
  process.stdout.write('PASS: polling fallback handles ENOSPC without fs.watch, detects create/update/delete, honors ignores, releases late native subscriptions after unsubscribe, preserves unrelated errors, and also engages for the ES module import path of the VS Code server\n');
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
}).finally(() => {
  Module._load = originalLoad;
  console.warn = originalWarn;
  delete process.env.BIONIC_WATCHER_POLL_INTERVAL_MS;
});
