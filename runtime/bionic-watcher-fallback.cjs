'use strict';

// Keep @parcel/watcher's native inotify backend as the fast path. Android may
// exhaust fs.inotify.max_user_watches on large home workspaces. The fallback
// below uses recursive fs.readdir/lstat polling only: it does not call fs.watch
// and therefore does not allocate additional inotify watches.

const Module = require('node:module');
const fs = require('node:fs/promises');
const path = require('node:path');
const originalLoad = Module._load;
const PATCH_MARK = Symbol.for('vscode-server-bionic.watcher-fallback.v2');
let fallbackWarningEmitted = false;

if (originalLoad[PATCH_MARK]) {
  return;
}

function isInotifyExhaustion(error) {
  if (!error) return false;
  if (error.code === 'ENOSPC' || error.errno === -28) return true;
  return /inotify[^\n]*(?:limit|watch)|(?:limit|watch)[^\n]*inotify|no space left on device/i.test(
    String(error.message || error)
  );
}

function getPollInterval() {
  const raw = Number.parseInt(process.env.BIONIC_WATCHER_POLL_INTERVAL_MS || '1000', 10);
  return Number.isInteger(raw) && raw >= 250 && raw <= 60000 ? raw : 1000;
}

function makeIgnoreMatcher(root, options, parent, watcherEntry) {
  const patterns = Array.isArray(options && options.ignore) ? options.ignore : [];
  if (patterns.length === 0) return () => false;

  let picomatch;
  try {
    const packageRequire = watcherEntry ? Module.createRequire(watcherEntry) : null;
    picomatch = packageRequire ? packageRequire('picomatch') : originalLoad.call(Module, 'picomatch', parent, false);
  } catch (error) {
    picomatch = originalLoad.call(Module, 'picomatch', parent, false);
  }
  if (typeof picomatch !== 'function') {
    throw new Error('Bionic polling watcher requires the picomatch dependency from @parcel/watcher');
  }

  const matchers = patterns.map((pattern) => {
    if (typeof pattern !== 'string' || pattern.length === 0) {
      throw new TypeError('@parcel/watcher ignore entries must be non-empty strings');
    }
    const absolute = path.isAbsolute(pattern) ? path.resolve(pattern) : null;
    const match = picomatch(pattern.replace(/\\/g, '/'), { dot: true });
    return (fullPath, relativePath) => {
      if (absolute && (fullPath === absolute || fullPath.startsWith(absolute + path.sep))) {
        return true;
      }
      if (!absolute) {
        const normalized = relativePath.split(path.sep).join('/');
        if (match(normalized) || match(normalized + '/') || match(normalized + '/__bionic_probe__')) return true;
        const exact = path.resolve(root, pattern);
        if (fullPath === exact || fullPath.startsWith(exact + path.sep)) return true;
      } else if (match(fullPath.split(path.sep).join('/')) || match(fullPath.split(path.sep).join('/') + '/__bionic_probe__')) {
        return true;
      }
      return false;
    };
  });

  return (fullPath, relativePath) => matchers.some((match) => match(fullPath, relativePath));
}

async function scanTree(root, ignored) {
  const entries = new Map();
  const queue = [root];
  let cursor = 0;

  // Bound concurrent directory scans. Polls never overlap; the next poll is
  // scheduled only after this complete traversal finishes.
  while (cursor < queue.length) {
    const batch = queue.slice(cursor, cursor + 4);
    cursor += batch.length;
    await Promise.all(batch.map(async (directory) => {
      let children;
      try {
        children = await fs.readdir(directory, { withFileTypes: true });
      } catch (error) {
        if (error && ['ENOENT', 'EACCES', 'EPERM'].includes(error.code)) return;
        throw error;
      }

      for (let offset = 0; offset < children.length; offset += 64) {
        const childBatch = children.slice(offset, offset + 64);
        const resolved = await Promise.all(childBatch.map(async (child) => {
          const fullPath = path.join(directory, child.name);
          const relativePath = path.relative(root, fullPath);
          if (ignored(fullPath, relativePath)) return null;
          try {
            const stat = await fs.lstat(fullPath, { bigint: true });
            return { fullPath, stat };
          } catch (error) {
            if (error && ['ENOENT', 'EACCES', 'EPERM'].includes(error.code)) return null;
            throw error;
          }
        }));

        for (const item of resolved) {
          if (!item) continue;
          const { fullPath, stat } = item;
          const isDirectory = stat.isDirectory();
          const fingerprint = [
            stat.mode,
            stat.size,
            stat.ino,
            stat.mtimeNs,
            stat.ctimeNs,
          ].map(String).join(':');
          entries.set(fullPath, { fingerprint, isDirectory });
          if (isDirectory && !stat.isSymbolicLink()) queue.push(fullPath);
        }
      }
    }));
  }
  return entries;
}

function diffTrees(previous, current) {
  const events = [];
  for (const [fullPath, oldEntry] of previous) {
    if (!current.has(fullPath)) {
      events.push({ type: 'delete', path: fullPath });
    }
  }
  for (const [fullPath, newEntry] of current) {
    const oldEntry = previous.get(fullPath);
    if (!oldEntry) {
      events.push({ type: 'create', path: fullPath });
    } else if (!newEntry.isDirectory && oldEntry.fingerprint !== newEntry.fingerprint) {
      events.push({ type: 'update', path: fullPath });
    }
  }
  const order = { delete: 0, create: 1, update: 2 };
  events.sort((left, right) => left.path.localeCompare(right.path) || order[left.type] - order[right.type]);
  return events;
}

async function createPollingSubscription(dir, callback, options, parent, watcherEntry) {
  const root = path.resolve(dir);
  const rootStat = await fs.stat(root);
  if (!rootStat.isDirectory()) {
    throw new Error(`Bionic polling watcher root is not a directory: ${root}`);
  }
  const ignored = makeIgnoreMatcher(root, options, parent, watcherEntry);
  const interval = getPollInterval();
  let previous = await scanTree(root, ignored);
  let stopped = false;
  let timer;
  let scanPromise = Promise.resolve();

  const poll = async () => {
    if (stopped) return;
    scanPromise = (async () => {
      const current = await scanTree(root, ignored);
      const events = diffTrees(previous, current);
      previous = current;
      if (!stopped && events.length) callback(null, events);
    })();
    try {
      await scanPromise;
    } catch (error) {
      if (!stopped) callback(error, []);
    }
    if (!stopped) timer = setTimeout(poll, interval);
  };

  timer = setTimeout(poll, interval);
  return {
    unsubscribe: async () => {
      if (stopped) return;
      stopped = true;
      if (timer) clearTimeout(timer);
      await scanPromise;
    }
  };
}

function createSubscription(nativeWatcher, parent, watcherEntry) {
  const activeByCallback = new WeakMap();

  function subscribe(dir, callback, options) {
    if (typeof callback !== 'function') {
      return Promise.reject(new TypeError('@parcel/watcher subscribe callback must be a function'));
    }

    let mode = 'starting-native';
    let nativeSubscription;
    let pollingSubscription;
    let nativeSubscribePromise;
    let fallbackPromise;
    let closed = false;
    let pendingNativeError;

    const record = {
      dir,
      unsubscribe: async () => {
        if (closed) return;
        closed = true;
        if (fallbackPromise) await fallbackPromise;
        if (pollingSubscription) {
          const subscription = pollingSubscription;
          pollingSubscription = undefined;
          await subscription.unsubscribe();
        } else if (nativeSubscription) {
          const subscription = nativeSubscription;
          nativeSubscription = undefined;
          await subscription.unsubscribe();
        }
        const records = activeByCallback.get(callback);
        if (records) {
          records.delete(record);
          if (records.size === 0) activeByCallback.delete(callback);
        }
      }
    };

    function beginFallback(error) {
      if (fallbackPromise) return fallbackPromise;
      mode = 'switching-to-polling';
      const interval = getPollInterval();
      if (!fallbackWarningEmitted) {
        fallbackWarningEmitted = true;
        console.warn('[Bionic] native file watcher exhausted inotify capacity; using recursive fs polling (interval=' + interval + 'ms) for this subscription:', dir);
      }
      fallbackPromise = (async () => {
        try {
          if (nativeSubscription) {
            const subscription = nativeSubscription;
            nativeSubscription = undefined;
            await subscription.unsubscribe();
          }
          if (closed) return;
          pollingSubscription = await createPollingSubscription(dir, callback, options, parent, watcherEntry);
          mode = 'polling';
        } catch (fallbackError) {
          mode = 'failed';
          if (!closed) callback(fallbackError || error, []);
        }
      })();
      return fallbackPromise;
    }

    function nativeCallback(error, events) {
      if (closed) return;
      if (mode === 'starting-native') {
        if (isInotifyExhaustion(error)) {
          pendingNativeError = error;
          return;
        }
        if (error) callback(error, []);
        else callback(null, events);
        return;
      }
      if (mode === 'native') {
        if (isInotifyExhaustion(error)) {
          void beginFallback(error);
          return;
        }
        callback(error, events);
      }
    }

    const records = activeByCallback.get(callback) || new Set();
    records.add(record);
    activeByCallback.set(callback, records);

    nativeSubscribePromise = Promise.resolve()
      .then(() => nativeWatcher.subscribe(dir, nativeCallback, options))
      .then(async (subscription) => {
        nativeSubscription = subscription;
        if (closed) {
          // Legacy unsubscribe(dir, callback) can race the async subscribe.
          // Close the just-created native handle immediately instead of leaking it.
          nativeSubscription = undefined;
          await subscription.unsubscribe();
          return { unsubscribe: record.unsubscribe };
        }
        mode = 'native';
        if (pendingNativeError) await beginFallback(pendingNativeError);
        return { unsubscribe: record.unsubscribe };
      });

    return nativeSubscribePromise.catch(async (error) => {
        if (!isInotifyExhaustion(error)) {
          const current = activeByCallback.get(callback);
          if (current) {
            current.delete(record);
            if (current.size === 0) activeByCallback.delete(callback);
          }
          throw error;
        }
        await beginFallback(error);
        return { unsubscribe: record.unsubscribe };
      });
  }

  async function unsubscribe(dir, callback) {
    const records = activeByCallback.get(callback);
    if (records) {
      const matching = [...records].filter((record) => record.dir === dir);
      if (matching.length) {
        await Promise.all(matching.map((record) => record.unsubscribe()));
        return;
      }
    }
    if (typeof nativeWatcher.unsubscribe === 'function') {
      return nativeWatcher.unsubscribe(dir, callback);
    }
  }

  const wrapped = Object.create(Object.getPrototypeOf(nativeWatcher));
  const descriptors = Object.getOwnPropertyDescriptors(nativeWatcher);
  delete descriptors.subscribe;
  delete descriptors.unsubscribe;
  Object.defineProperties(wrapped, descriptors);
  Object.defineProperty(wrapped, 'subscribe', { configurable: true, enumerable: true, writable: true, value: subscribe });
  if (typeof nativeWatcher.unsubscribe === 'function') {
    Object.defineProperty(wrapped, 'unsubscribe', { configurable: true, enumerable: true, writable: true, value: unsubscribe });
  }
  return wrapped;
}

// The VS Code server imports the watcher from an ES module:
//
//   import $s from "@parcel/watcher";
//
// Node resolves that bare specifier itself and then loads the package by its
// absolute file name, so Module._load never sees '@parcel/watcher'. A hook
// that only matches the bare specifier is dead code in the server, and the
// server logs its own "Inotify limit reached (ENOSPC)" instead of using the
// polling fallback. The request is therefore matched against the resolved
// file name as well.
function isWatcherRequest(request, watcherEntry) {
  if (request === '@parcel/watcher') return true;
  if (typeof request !== 'string' || request.length === 0) return false;
  if (watcherEntry) {
    try {
      if (path.resolve(request) === path.resolve(watcherEntry)) return true;
    } catch {}
  }
  return /@parcel[\\/]watcher/.test(request);
}

// The ES module importer keeps the module.exports object of the CommonJS
// package. A hook that returns a different object is ignored by that
// importer, so the exports object itself has to be patched in place. The
// native functions are captured first: the wrapper must call the native
// subscribe and not the patched exports.
function patchWatcherExports(exports, parent, watcherEntry) {
  if (!exports || exports[PATCH_MARK]) return false;
  const nativeSubscribe = exports.subscribe;
  const nativeUnsubscribe = exports.unsubscribe;
  if (typeof nativeSubscribe !== 'function') return false;
  const nativeWatcher = { subscribe: nativeSubscribe, unsubscribe: nativeUnsubscribe };
  const wrapped = createSubscription(nativeWatcher, parent, watcherEntry);
  Object.defineProperty(exports, 'subscribe', {
    configurable: true, enumerable: true, writable: true, value: wrapped.subscribe
  });
  if (typeof nativeUnsubscribe === 'function') {
    Object.defineProperty(exports, 'unsubscribe', {
      configurable: true, enumerable: true, writable: true, value: wrapped.unsubscribe
    });
  }
  Object.defineProperty(exports, PATCH_MARK, { value: true });
  return true;
}

const patchedLoad = function bionicWatcherModuleLoad(request, parent, isMain) {
  const loaded = Reflect.apply(originalLoad, this, [request, parent, isMain]);
  if (!loaded || loaded[PATCH_MARK]) return loaded;
  let watcherEntry;
  if (request === '@parcel/watcher') {
    try { watcherEntry = Module._resolveFilename(request, parent, isMain); } catch {}
  }
  if (!isWatcherRequest(request, watcherEntry)) return loaded;
  patchWatcherExports(loaded, parent, watcherEntry || (typeof request === 'string' ? request : undefined));
  return loaded;
};
Object.defineProperty(patchedLoad, PATCH_MARK, { value: true });
Module._load = patchedLoad;

// The hook above only runs when the module goes through Module._load. The
// watcher child process of the server is spawned before any import of the
// watcher can be observed, so the package is patched directly as well when
// the server root is known. VSCODE_AGENT_FOLDER points at
// <server-root>/.vscode-server, so the package lives in
// <server-root>/node_modules/@parcel/watcher.
function patchWatcherFromServerRoot() {
  const agentFolder = process.env.VSCODE_AGENT_FOLDER;
  if (!agentFolder) return false;
  const root = path.dirname(agentFolder);
  const entry = path.join(root, 'node_modules', '@parcel', 'watcher');
  let loaded;
  try {
    loaded = originalLoad.call(Module, entry, null, false);
  } catch (error) {
    return false;
  }
  return patchWatcherExports(loaded, null, entry);
}

const serverRootPatched = patchWatcherFromServerRoot();
process.stderr.write('[Bionic] watcher fallback shim active: loader-hook=on server-root-preload=' +
  (serverRootPatched ? 'patched' : 'skipped') + '\n');
