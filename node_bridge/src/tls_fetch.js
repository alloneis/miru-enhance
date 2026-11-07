'use strict';

const path = require('path');
const Module = require('module');

const {
  InvalidParamsError,
  BridgeTimeoutError,
} = require('./errors');

const bridgeRequire = Module.createRequire(
  path.resolve(__dirname, '..', 'package.json'),
);

const DEFAULT_MAX_BODY_BYTES = 8 * 1024 * 1024;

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

function createSessionJar() {
  const store = new Map();
  return {
    async setCookie(cookie, url) {
      try {
        const hostname = new URL(url).hostname;
        const separator = String(cookie).indexOf(';');
        const pair =
          separator >= 0
            ? String(cookie).slice(0, separator)
            : String(cookie);
        const equals = pair.indexOf('=');
        if (equals <= 0 || !hostname) {
          return;
        }
        const name = pair.slice(0, equals).trim();
        const value = pair.slice(equals + 1).trim();
        if (!store.has(hostname)) {
          store.set(hostname, new Map());
        }
        store.get(hostname).set(name, `${name}=${value}`);
      } catch (_) {
        // Ignore malformed cookies.
      }
    },
    getCookieString(url) {
      try {
        const hostname = new URL(url).hostname;
        const cookies = store.get(hostname);
        return cookies ? [...cookies.values()].join('; ') : '';
      } catch (_) {
        return '';
      }
    },
  };
}

// One Impit instance per (browser, sessionId) so connection pools and session
// cookies persist between calls. A `sessionId` activates a lightweight cookie
// jar scoped to that session.
const sessions = new Map();

function getSession(options) {
  const browser =
    typeof options.browser === 'string' && options.browser
      ? options.browser
      : 'chrome';
  const sessionId =
    typeof options.sessionId === 'string' ? options.sessionId : '';
  const key = `${browser}|${sessionId}|${options.proxyUrl || ''}|${options.followRedirects !== false}`;

  if (!sessions.has(key)) {
    const Impit = resolveImpitClass();
    sessions.set(
      key,
      new Impit({
        browser,
        followRedirects: options.followRedirects !== false,
        proxyUrl: options.proxyUrl || undefined,
        ...(sessionId ? { cookieJar: createSessionJar() } : {}),
      }),
    );
  }
  return sessions.get(key);
}

function headersToObject(headers) {
  const result = {};
  for (const [key, value] of headers.entries()) {
    const lower = key.toLowerCase();
    if (Object.prototype.hasOwnProperty.call(result, lower)) {
      result[lower] = `${result[lower]}, ${value}`;
    } else {
      result[lower] = value;
    }
  }
  return result;
}

function collectSetCookies(headers) {
  if (typeof headers.getSetCookie === 'function') {
    return headers.getSetCookie();
  }
  const cookies = [];
  for (const [key, value] of headers.entries()) {
    if (key.toLowerCase() === 'set-cookie') {
      cookies.push(value);
    }
  }
  return cookies;
}

async function tlsFetch(params = {}) {
  if (!params || typeof params !== 'object') {
    throw new InvalidParamsError('tlsFetch: params must be an object');
  }
  const url = String(params.url || '');
  if (!url) {
    throw new InvalidParamsError('tlsFetch: "url" is required');
  }

  const method = String(params.method || 'GET').toUpperCase();
  const timeoutMs =
    typeof params.timeoutMs === 'number' && params.timeoutMs > 0
      ? Math.floor(params.timeoutMs)
      : 15000;
  const maxBodyBytes =
    typeof params.maxBodyBytes === 'number' && params.maxBodyBytes > 0
      ? Math.floor(params.maxBodyBytes)
      : DEFAULT_MAX_BODY_BYTES;

  const headers =
    params.headers && typeof params.headers === 'object' ? params.headers : {};

  let body = params.body == null ? undefined : params.body;
  if (body !== undefined && params.binary === true && typeof body === 'string') {
    body = Buffer.from(body, 'base64');
  }

  const session = getSession(params);
  const controller = new AbortController();
  const timer = setTimeout(
    () => controller.abort(new Error(`tlsFetch timed out after ${timeoutMs}ms`)),
    timeoutMs,
  );
  if (timer.unref) {
    timer.unref();
  }

  const startedAt = Date.now();
  let response;
  try {
    response = await session.fetch(url, {
      method,
      headers,
      ...(body !== undefined ? { body } : {}),
      timeout: timeoutMs,
      signal: controller.signal,
      redirect: params.followRedirects === false ? 'manual' : 'follow',
    });
  } catch (err) {
    const aborted = controller.signal.aborted;
    if (aborted || /timed? ?out/i.test(String((err && err.message) || err))) {
      throw new BridgeTimeoutError(
        `tlsFetch timed out after ${timeoutMs}ms`,
        { url, timeoutMs },
      );
    }
    throw err;
  } finally {
    clearTimeout(timer);
  }

  const bytes = Buffer.from(await response.bytes());
  const truncated = bytes.length > maxBodyBytes;
  const limited = truncated ? bytes.subarray(0, maxBodyBytes) : bytes;
  const bodyEncoding = params.binary === true ? 'base64' : 'utf8';
  const bodyText =
    bodyEncoding === 'base64'
      ? limited.toString('base64')
      : limited.toString('utf8');

  return {
    status: response.status,
    statusText: response.statusText || '',
    url: response.url || url,
    headers: headersToObject(response.headers),
    cookies: collectSetCookies(response.headers),
    body: bodyText,
    bodyEncoding,
    truncated,
    elapsedMs: Date.now() - startedAt,
  };
}

module.exports = { tlsFetch };
