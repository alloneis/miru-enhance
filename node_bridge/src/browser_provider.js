'use strict';

const fs = require('fs');
const path = require('path');

const { InvalidParamsError, BridgeTimeoutError } = require('./errors');

function normalizeProxy(proxyUrl) {
  if (!proxyUrl) {
    return {};
  }
  try {
    const parsed = new URL(proxyUrl);
    if (!parsed.hostname || !parsed.port) {
      return {};
    }
    return {
      host: parsed.hostname,
      port: parsed.port,
      username: parsed.username ? decodeURIComponent(parsed.username) : undefined,
      password: parsed.password ? decodeURIComponent(parsed.password) : undefined,
    };
  } catch (_) {
    return {};
  }
}

function resolveChromePath(explicitPath) {
  const candidates = [];
  if (explicitPath) {
    candidates.push(explicitPath);
  }
  if (process.env.CHROME_PATH) {
    candidates.push(process.env.CHROME_PATH);
  }
  if (process.platform === 'win32') {
    const localAppData = process.env.LOCALAPPDATA || '';
    candidates.push(
      'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
      'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
      path.join(localAppData, 'Google', 'Chrome', 'Application', 'chrome.exe'),
      'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
      'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
    );
  } else {
    candidates.push(
      '/usr/bin/google-chrome',
      '/usr/bin/google-chrome-stable',
      '/usr/bin/chromium',
      '/usr/bin/chromium-browser',
      '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
      '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
    );
  }
  for (const candidate of candidates) {
    if (candidate && fs.existsSync(candidate)) {
      return candidate;
    }
  }
  // Let chrome-launcher use its own detection (CHROME_PATH, registry, etc.).
  return undefined;
}

// `browser.render` is single-flight: concurrent calls queue behind one live
// Chrome so we never launch N browsers at once.
let browserQueue = Promise.resolve();

function renderPage(params = {}) {
  const task = browserQueue.then(
    () => doRender(params),
    () => doRender(params),
  );
  browserQueue = task.then(
    () => undefined,
    () => undefined,
  );
  return task;
}

async function doRender(params = {}) {
  if (!params || typeof params !== 'object') {
    throw new InvalidParamsError('browser.render: params must be an object');
  }
  const url = String(params.url || '');
  if (!url) {
    return {
      success: false,
      html: '',
      cookies: '',
      currentUrl: url,
      jsResult: null,
      error: 'Browser render URL is empty',
    };
  }

  const timeoutMs =
    typeof params.timeoutMs === 'number' && params.timeoutMs > 0
      ? Math.floor(params.timeoutMs)
      : 15000;

  const { connect } = require('puppeteer-real-browser');
  const chromePath = resolveChromePath(params.executablePath);
  const proxy = normalizeProxy(params.proxyUrl);

  let browser;
  let page;
  try {
    const connected = await withTimeout(
      connect({
        headless: params.headless !== false,
        turnstile: params.turnstile !== false,
        customConfig: chromePath ? { chromePath } : {},
        connectOption: {},
        proxy,
      }),
      timeoutMs,
      'browser.connect timed out',
    );
    browser = connected.browser;
    page = connected.page;

    if (params.headers && typeof params.headers === 'object') {
      await page.setExtraHTTPHeaders(params.headers);
    }
    if (params.userAgent) {
      await page.setUserAgent(String(params.userAgent));
    }

    await withTimeout(
      page.goto(url, {
        waitUntil: 'domcontentloaded',
        timeout: timeoutMs,
      }),
      timeoutMs,
      'page.goto timed out',
    );

    if (params.waitForSelector) {
      await withTimeout(
        page.waitForSelector(String(params.waitForSelector), {
          timeout: timeoutMs,
        }),
        timeoutMs,
        'waitForSelector timed out',
      );
    }

    const html = await page.content();
    const cookieList = await page.cookies();
    const cookies = cookieList
      .map((cookie) => `${cookie.name}=${cookie.value}`)
      .join('; ');
    let jsResult = null;
    if (params.evaluateJs) {
      jsResult = await page.evaluate(String(params.evaluateJs));
    }

    return {
      success: true,
      html,
      cookies,
      currentUrl: page.url(),
      jsResult: jsResult === undefined ? null : jsResult,
      error: null,
    };
  } catch (err) {
    if (err instanceof BridgeTimeoutError) {
      throw err;
    }
    return {
      success: false,
      html: '',
      cookies: '',
      currentUrl: url,
      jsResult: null,
      error: String((err && err.message) || err),
    };
  } finally {
    if (browser) {
      await safeCloseBrowser(browser);
    }
  }
}

async function safeCloseBrowser(browser) {
  try {
    await browser.close();
  } catch (_) {
    // Fall back to a hard disconnect.
    try {
      browser.disconnect();
    } catch (_) {
      // Ignore.
    }
  }
}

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
    promise.then(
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

module.exports = { renderPage };
