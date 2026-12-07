#!/usr/bin/env node
'use strict';

const { startBridge } = require('./src/server');

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg.startsWith('--')) {
      const equals = arg.indexOf('=');
      if (equals >= 0) {
        args[arg.slice(2, equals)] = arg.slice(equals + 1);
      } else if (i + 1 < argv.length && !argv[i + 1].startsWith('--')) {
        args[arg.slice(2)] = argv[i + 1];
        i += 1;
      } else {
        args[arg.slice(2)] = true;
      }
    }
  }
  return args;
}

function parseOptionalInt(value) {
  const parsed = Number.parseInt(String(value), 10);
  return Number.isInteger(parsed) ? parsed : null;
}

const args = parseArgs(process.argv.slice(2));
const env = process.env;

const config = {
  parentPid: parseOptionalInt(
    args['parent-pid'] ?? env.MIRU_BRIDGE_PARENT_PID,
  ),
  host: args.host || env.MIRU_BRIDGE_HOST || '127.0.0.1',
  port: parseOptionalInt(args.port ?? env.MIRU_BRIDGE_PORT) ?? 0,
  standalone:
    args.standalone === true ||
    args.standalone === 'true' ||
    env.MIRU_BRIDGE_STANDALONE === '1',
  workDir:
    args['work-dir'] || env.MIRU_BRIDGE_WORK_DIR || process.cwd(),
  token: args.token || env.MIRU_BRIDGE_TOKEN || null,
  readyToken: args['ready-token'] || env.MIRU_BRIDGE_READY_TOKEN || null,
  logFile: args['log-file'] || env.MIRU_BRIDGE_LOG_FILE || null,
  selfTest: args['self-test'] === true || args['self-test'] === 'true',
};

startBridge(config)
  .then(async (bridge) => {
    if (!config.selfTest) {
      return;
    }
    try {
      const vmRunner = require('./src/vm_runner');
      const result = await vmRunner.execJs({
        code: 'export function ping() { return "pong"; }',
        fnName: 'ping',
        args: [],
      });
      if (result !== 'pong') {
        throw new Error(`self-test returned unexpected result: ${result}`);
      }
      process.stderr.write('[self-check] SELF_CHECK_OK\n');
      process.exitCode = 0;
    } catch (err) {
      process.stderr.write(
        `[self-check] FAILED: ${(err && err.message) || err}\n`,
      );
      process.exitCode = 1;
    } finally {
      await bridge.shutdown();
    }
  })
  .catch((err) => {
    process.stderr.write(
      `[miru-node-bridge] fatal: ${(err && err.stack) || err}\n`,
    );
    process.exit(1);
  });
