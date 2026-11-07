'use strict';

const crypto = require('crypto');
const path = require('path');
const util = require('util');
const vm = require('vm');
const Module = require('module');

const { transformSync } = require('esbuild');
const { parseHTML } = require('linkedom');

const { InvalidParamsError, BridgeTimeoutError } = require('./errors');

// The sandbox `require` is anchored to node_bridge/package.json so extension
// code can load every pinned CJS/ESM-wrapped dependency (impit, crypto-js,
// esbuild, linkedom, puppeteer-real-browser, ...) exactly like the host.
const bridgeRequire = Module.createRequire(
  path.resolve(__dirname, '..', 'package.json'),
);

const DEFAULT_UA =
  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

const DEFAULT_EXEC_TIMEOUT_MS = 15000;
const VM_CACHE_CAPACITY = 64;

class LruCache {
  constructor(capacity = VM_CACHE_CAPACITY) {
    this.capacity = capacity;
    this.map = new Map();
    this.hits = 0;
    this.misses = 0;
  }

  get(key) {
    const value = this.map.get(key);
    if (value === undefined) {
      this.misses += 1;
      return undefined;
    }
    this.hits += 1;
    // Refresh LRU ordering on access.
    this.map.delete(key);
    this.map.set(key, value);
    return value;
  }

  set(key, value) {
    if (this.map.has(key)) {
      this.map.delete(key);
    }
    this.map.set(key, value);
    while (this.map.size > this.capacity) {
      const oldest = this.map.keys().next().value;
      this.map.delete(oldest);
    }
  }

  markMiss() {
    this.misses += 1;
  }

  clear() {
    this.map.clear();
    this.hits = 0;
    this.misses = 0;
  }

  stats() {
    return {
      size: this.map.size,
      capacity: this.capacity,
      hits: this.hits,
      misses: this.misses,
    };
  }
}

const vmCache = new LruCache();

// esbuild 0.25.0 already supports `node24`; the fallback keeps the bridge
// functional if a future pin drops it.
function resolveEsbuildTarget() {
  try {
    transformSync('const x = 1;', { target: 'node24' });
    return 'node24';
  } catch (_) {
    return 'node20';
  }
}

const ESBUILD_TARGET = resolveEsbuildTarget();

function resolveImpitClass() {
  const mod = bridgeRequire('impit');
  if (typeof mod === 'function') {
    return mod;
  }
  if (mod && typeof mod.Impit === 'function') {
    return mod.Impit;
  }
  if (mod && typeof mod.default === 'function') {
    return mod.default;
  }
  throw new Error('impit: could not resolve the Impit class');
}

function createVmConsole() {
  const write = (...args) => {
    const message = util.format(...args);
    try {
      process.stderr.write(`[vm] ${message}\n`);
    } catch (_) {
      // Ignore broken stderr during teardown.
    }
  };
  return {
    log: write,
    info: write,
    warn: write,
    error: write,
    debug: write,
    assert: (condition, ...args) => {
      if (!condition) {
        write('Assertion failed:', ...args);
      }
    },
  };
}

/// Builds the hybrid Node + browser-like sandbox used by every `vm.Script`.
/// `window`/`self`/`global`/`globalThis` all alias the same sandbox object so
/// anti-crawl code sees a coherent DOM/NPM environment.
function createHybridSandbox(options = {}) {
  const requestedUrl = options.url || '';
  const targetUrl = /^https?:\/\//i.test(requestedUrl)
    ? requestedUrl
    : 'https://example.com/';
  const parsedUrl = new URL(targetUrl);
  const domWindow = parseHTML(
    '<!doctype html><html><head></head><body></body></html>',
  );
  const document = domWindow.document;

  const sandbox = {};

  sandbox.Buffer = Buffer;
  // Expose a read-only, desensitised `process` shim instead of the host
  // process. Extension code must never be able to `process.exit()`,
  // `process.kill()` / `abort()`, or read/mutate the sidecar environment.
  sandbox.process = {
    env: Object.freeze({}),
    version: process.version,
    versions: Object.freeze({ ...process.versions }),
    platform: process.platform,
    arch: process.arch,
    cwd: () => '/',
    nextTick: process.nextTick,
  };
  sandbox.console = createVmConsole();
  sandbox.setTimeout = setTimeout;
  sandbox.clearTimeout = clearTimeout;
  sandbox.setInterval = setInterval;
  sandbox.clearInterval = clearInterval;
  sandbox.setImmediate = setImmediate;
  sandbox.clearImmediate = clearImmediate;
  sandbox.queueMicrotask = queueMicrotask;
  sandbox.TextEncoder = TextEncoder;
  sandbox.TextDecoder = TextDecoder;
  sandbox.URL = URL;
  sandbox.URLSearchParams = URLSearchParams;
  sandbox.crypto = globalThis.crypto || require('crypto').webcrypto;
  sandbox.fetch = globalThis.fetch;
  if (globalThis.performance) {
    sandbox.performance = globalThis.performance;
  }

  sandbox.atob = (data) => Buffer.from(String(data), 'base64').toString('binary');
  sandbox.btoa = (data) => Buffer.from(String(data), 'binary').toString('base64');

  sandbox.navigator = {
    userAgent: options.userAgent || DEFAULT_UA,
    platform: 'Win32',
    language: 'zh-CN',
    languages: ['zh-CN', 'zh', 'en'],
    webdriver: false,
    vendor: 'Google Inc.',
    hardwareConcurrency: 8,
    maxTouchPoints: 0,
  };

  sandbox.document = document;
  sandbox.location = {
    href: targetUrl,
    protocol: parsedUrl.protocol,
    host: parsedUrl.host,
    hostname: parsedUrl.hostname,
    port: parsedUrl.port,
    pathname: parsedUrl.pathname,
    search: parsedUrl.search,
    hash: parsedUrl.hash,
    origin: parsedUrl.origin,
    toString: () => targetUrl,
  };

  sandbox.require = bridgeRequire;
  sandbox.module = { exports: {} };
  sandbox.exports = sandbox.module.exports;
  sandbox.Impit = resolveImpitClass();
  sandbox.CryptoJS = bridgeRequire('crypto-js');
  sandbox.parseHTML = parseHTML;

  sandbox.global = sandbox;
  sandbox.globalThis = sandbox;
  sandbox.self = sandbox;
  sandbox.window = sandbox;
  return sandbox;
}

function transformWithEsbuild(code, options = {}) {
  const sourcefile =
    options.filename || options.url || 'miru-vm-entry.ts';
  try {
    return transformSync(code, {
      loader: 'ts',
      format: 'cjs',
      target: ESBUILD_TARGET,
      platform: 'node',
      sourcefile,
      charset: 'utf8',
      legalComments: 'none',
    });
  } catch (err) {
    const details =
      err && Array.isArray(err.errors) && err.errors.length
        ? err.errors.map((entry) => entry.text).join('; ')
        : String((err && err.message) || err);
    throw new InvalidParamsError(`esbuild transform failed: ${details}`);
  }
}

/// Appends the resolver trampoline in the same lexical scope as the compiled
/// user code. It supports `function fn() {}`, `const fn = () => {}`,
/// `export function fn`, `export default function`, and `module.exports.fn`.
function buildWrappedCode(transformedCode) {
  return `
'use strict';
${transformedCode}
;(function () {
  var resolveName = function (name) {
    var candidates = [];
    if (typeof module !== 'undefined' && module && module.exports) {
      var mod = module.exports;
      if (typeof mod === 'function') {
        candidates.push(mod);
      } else if (typeof mod === 'object') {
        if (name && typeof mod[name] === 'function') {
          candidates.push(mod[name]);
        }
        if (typeof mod.default === 'function') {
          candidates.push(mod.default);
        }
      }
    }
    if (typeof exports !== 'undefined' && exports && name &&
        typeof exports[name] === 'function') {
      candidates.push(exports[name]);
    }
    if (name && typeof globalThis[name] === 'function') {
      candidates.push(globalThis[name]);
    }
    try {
      var local = eval(name);
      if (typeof local === 'function') {
        candidates.push(local);
      }
    } catch (_) {
      // Not a valid identifier or not lexically visible.
    }
    for (var i = 0; i < candidates.length; i += 1) {
      if (typeof candidates[i] === 'function') {
        return candidates[i];
      }
    }
    return null;
  };
  globalThis.__miru_resolve_fn__ = resolveName;
})();
`;
}

function normalizeResult(value) {
  if (value === undefined) {
    return null;
  }
  if (Buffer.isBuffer(value)) {
    return {
      type: 'Buffer',
      encoding: 'base64',
      data: value.toString('base64'),
    };
  }
  if (typeof value === 'function') {
    return { type: 'Function', name: value.name || 'anonymous' };
  }
  if (typeof value === 'bigint') {
    return value.toString();
  }
  if (value instanceof Error) {
    throw value;
  }
  try {
    return JSON.parse(JSON.stringify(value));
  } catch (_) {
    try {
      return String(value);
    } catch (_) {
      return null;
    }
  }
}

/// Race a promise against a timeout, rejecting with [BridgeTimeoutError]
/// when the asynchronous extension call never settles.
function withTimeout(promise, timeoutMs, message) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      reject(
        new BridgeTimeoutError(message, {
          timeoutMs,
        }),
      );
    }, timeoutMs);
    if (timer.unref) {
      timer.unref();
    }
    Promise.resolve(promise).then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      (err) => {
        clearTimeout(timer);
        reject(err);
      },
    );
  });
}

/// Layer 1: hybrid sandbox. Layer 2: esbuild ESM/TS/CJS transform.
/// Layer 3: vm.Script compilation + cached execution. Layer 4: trampoline
/// function resolution and invocation.
async function execJs(payload = {}) {
  const code = payload.code;
  const fnName = payload.fnName;
  const args = Array.isArray(payload.args) ? payload.args : [];
  const options =
    payload.options && typeof payload.options === 'object'
      ? payload.options
      : {};

  if (typeof code !== 'string' || code.length === 0) {
    throw new InvalidParamsError('vm.exec: "code" must be a non-empty string');
  }
  if (typeof fnName !== 'string' || fnName.length === 0) {
    throw new InvalidParamsError('vm.exec: "fnName" must be a non-empty string');
  }

  const cacheKey = crypto
    .createHash('sha256')
    .update(`${code}\u0000${options.url || ''}`)
    .digest('hex');

  const timeoutMs = Number(options.timeout) || DEFAULT_EXEC_TIMEOUT_MS;

  let cached;
  if (options.resetCache) {
    // A forced recompile is, by definition, a cache miss.
    vmCache.markMiss();
  } else {
    cached = vmCache.get(cacheKey);
  }
  if (cached === undefined) {
    const transformed = transformWithEsbuild(code, options);
    const filename =
      options.filename || options.url || `miru-vm-${cacheKey.slice(0, 8)}.js`;
    const script = new vm.Script(buildWrappedCode(transformed.code), {
      filename,
      displayErrors: true,
    });
    const sandbox = createHybridSandbox(options);
    const context = vm.createContext(sandbox, {
      name: 'miru-vm-context',
    });
    script.runInContext(context, {
      timeout: timeoutMs,
      displayErrors: true,
    });
    // Cache the live context together with the compiled script so repeated
    // calls reuse the DOM environment and top-level closure state.
    cached = { context, script };
    vmCache.set(cacheKey, cached);
  }

  const context = cached.context;
  const resolveFn = context.__miru_resolve_fn__;
  if (typeof resolveFn !== 'function') {
    throw new Error('vm.exec: resolver trampoline missing from context');
  }
  const fn = resolveFn(fnName);
  if (typeof fn !== 'function') {
    throw new Error(`vm.exec: function "${fnName}" was not found`);
  }

  const result = await withTimeout(
    fn.apply(context, args),
    timeoutMs,
    `vm.exec: function "${fnName}" timed out`,
  );
  return normalizeResult(result);
}

/// PyExecJS-style convenience wrapper: the code body is placed inside an
/// `export default async function(params, args) { ... }` and both parameters
/// receive the caller-supplied `params`.
async function evalNode(payload = {}) {
  const code = payload.code;
  const params =
    payload.params && typeof payload.params === 'object' ? payload.params : {};
  const options =
    payload.options && typeof payload.options === 'object'
      ? payload.options
      : {};

  if (typeof code !== 'string') {
    throw new InvalidParamsError('vm.eval: "code" must be a string');
  }

  const wrapped = `export default async function(params, args) {\n${code}\n}`;
  return execJs({
    code: wrapped,
    fnName: 'default',
    args: [params, params],
    options: {
      ...options,
      filename: options.filename || 'miru-eval-node.mjs',
    },
  });
}

function getVmStats() {
  return vmCache.stats();
}

function clearVmCache() {
  vmCache.clear();
}

module.exports = {
  createHybridSandbox,
  execJs,
  evalNode,
  getVmStats,
  clearVmCache,
};
