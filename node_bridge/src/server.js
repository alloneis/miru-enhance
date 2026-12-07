'use strict';

const crypto = require('crypto');
const http = require('http');

const { createLogger } = require('./logger');
const { setupShutdown } = require('./shutdown');
const {
  BridgeError,
  MethodNotFoundError,
} = require('./errors');
const {
  execJs,
  evalNode,
  getVmStats,
  clearVmCache,
} = require('./vm_runner');
const { tlsFetch } = require('./tls_fetch');
const { renderPage } = require('./browser_provider');

const MAX_BODY_BYTES = 32 * 1024 * 1024;

function randomToken() {
  return crypto.randomBytes(32).toString('hex');
}

function isAuthorized(req, token) {
  const header = req.headers.authorization || '';
  if (!header.startsWith('Bearer ')) {
    return false;
  }
  const provided = Buffer.from(header.slice('Bearer '.length), 'utf8');
  const expected = Buffer.from(String(token), 'utf8');
  if (provided.length !== expected.length) {
    return false;
  }
  return crypto.timingSafeEqual(provided, expected);
}

function readBody(req) {
  return new Promise((resolve) => {
    const chunks = [];
    let size = 0;
    let settled = false;

    const settle = (value) => {
      if (!settled) {
        settled = true;
        resolve(value);
      }
    };

    req.on('data', (chunk) => {
      if (settled) {
        return;
      }
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        req.destroy();
        settle({ ok: false, status: 413, message: 'payload too large' });
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      settle({
        ok: true,
        body: Buffer.concat(chunks).toString('utf8'),
      });
    });
    req.on('error', () => {
      settle({ ok: false, status: 400, message: 'request stream failed' });
    });
  });
}

function toRpcError(err) {
  if (err instanceof BridgeError) {
    return {
      code: err.code,
      message: err.message,
      ...(err.data !== undefined ? { data: err.data } : {}),
    };
  }
  const message = String((err && err.message) || err);
  const timedOut =
    (err && err.code === 'ERR_SCRIPT_EXECUTION_TIMEOUT') ||
    (err && err.name === 'TimeoutError') ||
    /timed? ?out/i.test(message);
  if (timedOut) {
    return {
      code: -32001,
      message: message || 'Operation timed out',
      data: { name: err && err.name },
    };
  }
  return {
    code: -32000,
    message: message || 'Internal bridge error',
    data: {
      name: err && err.name,
      stack: err && err.stack,
    },
  };
}

function send(res, payload, statusCode = 200) {
  res.writeHead(statusCode, {
    'Content-Type': 'application/json',
    'Cache-Control': 'no-store',
    'X-Miru-Bridge': '1',
  });
  res.end(JSON.stringify(payload));
}

async function dispatch(ctx, method, params) {
  switch (method) {
    case 'system.ping':
      return {
        pong: true,
        timestamp: Date.now(),
        node: process.version,
        pid: process.pid,
        uptimeMs: Math.round(process.uptime() * 1000),
      };
    case 'system.version':
      return {
        version: 1,
        node: process.version,
        bridge: 'miru-node-bridge',
      };
    case 'vm.exec':
      return await execJs(params);
    case 'vm.eval':
      return await evalNode(params);
    case 'vm.cacheStats':
      return getVmStats();
    case 'vm.clearCache':
      clearVmCache();
      return { ok: true };
    case 'tlsFetch':
    case 'fetch.fetchUrl':
      return await tlsFetch(params);
    case 'browser.render':
    case 'browser.renderPage':
      return await renderPage(params);
    case 'system.shutdown':
      setTimeout(() => {
        gracefulShutdown(ctx).catch(() => process.exit(0));
      }, 50);
      return { ok: true, pid: process.pid };
    default:
      throw new MethodNotFoundError(method);
  }
}

async function handleRequest(ctx, req, res) {
  if (!isAuthorized(req, ctx.token)) {
    res.writeHead(401, { 'Content-Type': 'text/plain' });
    res.end('unauthorized');
    return;
  }

  if (req.method === 'GET' && req.url === '/health') {
    send(res, {
      status: 'ok',
      version: 1,
      node: process.version,
      pid: process.pid,
      uptimeMs: Math.round(process.uptime() * 1000),
      running: ctx.active.size,
    });
    return;
  }

  if (req.method !== 'POST' || req.url !== '/rpc') {
    res.writeHead(404, { 'Content-Type': 'text/plain' });
    res.end('not found');
    return;
  }

  const bodyResult = await readBody(req);
  if (!bodyResult.ok) {
    if (!res.headersSent && !res.writableEnded) {
      res.writeHead(bodyResult.status, { 'Content-Type': 'text/plain' });
      res.end(bodyResult.message || 'bad request');
    }
    return;
  }

  let request;
  try {
    request = JSON.parse(bodyResult.body);
  } catch (err) {
    send(res, {
      jsonrpc: '2.0',
      id: null,
      error: {
        code: -32700,
        message: 'Parse error',
        data: String((err && err.message) || err),
      },
    });
    return;
  }

  if (!request || typeof request !== 'object' || Array.isArray(request)) {
    send(res, {
      jsonrpc: '2.0',
      id: null,
      error: { code: -32600, message: 'Invalid Request' },
    });
    return;
  }

  const isNotification = request.id === undefined || request.id === null;
  const id = request.id;
  const method = request.method;
  const params = request.params === undefined ? {} : request.params;

  if (typeof method !== 'string' || method.length === 0) {
    send(res, {
      jsonrpc: '2.0',
      id,
      error: { code: -32600, message: 'Invalid Request: method must be a string' },
    });
    return;
  }
  if (params !== null && (typeof params !== 'object' || Array.isArray(params))) {
    send(res, {
      jsonrpc: '2.0',
      id,
      error: { code: -32602, message: 'Invalid params' },
    });
    return;
  }

  ctx.active.add(req);
  try {
    const result = await dispatch(ctx, method, params);
    if (!isNotification) {
      send(res, { jsonrpc: '2.0', id, result });
    } else {
      res.end();
    }
  } catch (err) {
    ctx.logger.error(
      `method "${method}" failed: ${(err && err.message) || err}`,
    );
    if (!isNotification) {
      send(res, { jsonrpc: '2.0', id, error: toRpcError(err) });
    } else {
      res.end();
    }
  } finally {
    ctx.active.delete(req);
  }
}

async function gracefulShutdown(ctx) {
  if (ctx.shuttingDown) {
    return;
  }
  ctx.shuttingDown = true;
  ctx.logger.info('graceful shutdown requested');
  if (ctx.stopWatch) {
    try {
      ctx.stopWatch();
    } catch (_) {
      // Ignore.
    }
  }
  try {
    ctx.server.close(() => {});
  } catch (_) {
    // Ignore.
  }
  try {
    ctx.server.closeAllConnections();
  } catch (_) {
    // Ignore on older runtimes.
  }
  for (const socket of ctx.sockets) {
    try {
      socket.destroy();
    } catch (_) {
      // Ignore.
    }
  }
  ctx.logger.close();
  process.exit(0);
}

async function startBridge(config = {}) {
  const logger = createLogger(config);
  const token = config.token || randomToken();
  const readyToken = config.readyToken || randomToken();
  const parentPid = config.parentPid || null;

  const ctx = {
    logger,
    token,
    parentPid,
    sockets: new Set(),
    active: new Set(),
    shuttingDown: false,
    stopWatch: null,
    server: null,
  };

  const server = http.createServer((req, res) => {
    handleRequest(ctx, req, res).catch((err) => {
      ctx.logger.error(
        `unhandled request error: ${(err && err.stack) || err}`,
      );
      if (!res.headersSent && !res.writableEnded) {
        res.writeHead(500, { 'Content-Type': 'text/plain' });
        res.end('internal error');
      } else {
        try {
          res.end();
        } catch (_) {
          // Ignore.
        }
      }
    });
  });

  server.requestTimeout = Number(config.requestTimeout) || 300000;
  server.headersTimeout = 15000;
  server.keepAliveTimeout = 5000;
  server.maxHeadersCount = 100;
  server.on('connection', (socket) => {
    ctx.sockets.add(socket);
    socket.on('close', () => ctx.sockets.delete(socket));
  });

  const bindHost = config.host || '127.0.0.1';
  const bindPort = Number.isInteger(config.port) && config.port >= 0 ? config.port : 0;

  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(bindPort, bindHost, () => {
      server.removeListener('error', reject);
      resolve();
    });
  });

  ctx.server = server;
  const address = server.address();
  const port =
    address && typeof address === 'object' ? address.port : bindPort;

  ctx.stopWatch = setupShutdown({
    parentPid,
    standalone: Boolean(config.standalone),
    logger,
    shutdown: () => gracefulShutdown(ctx),
  });

  // The ONLY protocol line ever written to stdout.
  process.stdout.write(`MIRU_BRIDGE_READY_${readyToken} {"port":${port}}\n`);
  logger.info(
    `bridge ready pid=${process.pid} port=${port} ` +
      `node=${process.version} parentPid=${parentPid || '-'} ` +
      `workDir=${config.workDir || process.cwd()}`,
  );

  return {
    server,
    port,
    shutdown: () => gracefulShutdown(ctx),
  };
}

module.exports = { startBridge };
