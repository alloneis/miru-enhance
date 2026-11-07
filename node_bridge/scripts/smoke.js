'use strict';

const { spawn } = require('child_process');
const crypto = require('crypto');
const http = require('http');

const token = crypto.randomBytes(16).toString('hex');
const readyToken = crypto.randomBytes(16).toString('hex');

const child = spawn(process.execPath, ['index.js', '--parent-pid', String(process.pid)], {
  cwd: __dirname + '/..',
  env: {
    ...process.env,
    MIRU_BRIDGE_TOKEN: token,
    MIRU_BRIDGE_READY_TOKEN: readyToken,
  },
  stdio: ['pipe', 'pipe', 'inherit'],
});

function call(port, method, params, useToken = token) {
  return new Promise((resolve, reject) => {
    const payload = JSON.stringify({ jsonrpc: '2.0', id: 1, method, params });
    const req = http.request(
      {
        host: '127.0.0.1',
        port,
        path: '/rpc',
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: 'Bearer ' + useToken,
        },
      },
      (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => resolve({ status: res.statusCode, body: Buffer.concat(chunks).toString('utf8') }));
      },
    );
    req.on('error', reject);
    req.end(payload);
  });
}

let buffer = '';
child.stdout.on('data', (chunk) => {
  buffer += chunk.toString('utf8');
  const lines = buffer.split('\n');
  buffer = lines.pop();
  for (const line of lines) {
    if (line.startsWith('MIRU_BRIDGE_READY_' + readyToken)) {
      const port = JSON.parse(line.slice(('MIRU_BRIDGE_READY_' + readyToken).length).trim()).port;
      run(port).catch((err) => {
        console.error('SMOKE FAIL', err);
        child.kill();
        process.exit(1);
      });
    }
  }
});

async function run(port) {
  const bad = await call(port, 'system.ping', {}, 'wrong-token');
  if (bad.status !== 401) throw new Error('expected 401, got ' + bad.status);

  const ping = await call(port, 'system.ping', {});
  const pingBody = JSON.parse(ping.body);
  if (pingBody.result.pong !== true) throw new Error('ping failed: ' + ping.body);

  const exec = await call(port, 'vm.exec', {
    code: 'export function add(a, b) { return a + b; }',
    fnName: 'add',
    args: [20, 22],
  });
  const execBody = JSON.parse(exec.body);
  if (execBody.result !== 42) throw new Error('vm.exec failed: ' + exec.body);

  const evalRes = await call(port, 'vm.eval', {
    code: 'return process.version + ":" + String(params.seed);',
    params: { seed: 'miru' },
  });
  const evalBody = JSON.parse(evalRes.body);
  if (typeof evalBody.result !== 'string' || !evalBody.result.startsWith('v')) {
    throw new Error('vm.eval failed: ' + evalRes.body);
  }

  const stats = JSON.parse((await call(port, 'vm.cacheStats', {})).body);
  if (!(stats.result.misses >= 2)) throw new Error('cache stats failed: ' + stats.body);

  const unknown = await call(port, 'no.such.method', {});
  const unknownBody = JSON.parse(unknown.body);
  if (unknownBody.error.code !== -32601) throw new Error('method-not-found failed: ' + unknown.body);

  await call(port, 'system.shutdown', {});
  const code = await new Promise((resolve) => child.on('exit', resolve));
  if (code !== 0) throw new Error('expected clean exit 0, got ' + code);
  console.log('SMOKE_OK');
}
