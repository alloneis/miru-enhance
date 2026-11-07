'use strict';

const fs = require('fs');

/// Diagnostics logger that only ever writes to stderr and, optionally, a log
/// file. Stdout is reserved exclusively for the one-time handshake line.
function createLogger(config = {}) {
  const logFile = config.logFile || null;
  const stream = logFile
    ? fs.createWriteStream(logFile, { flags: 'a' })
    : null;

  const write = (level, message) => {
    const line = `[${new Date().toISOString()}] [${level}] ${message}\n`;
    try {
      process.stderr.write(line);
    } catch (_) {
      // Ignore broken stderr during process teardown.
    }
    if (stream) {
      try {
        stream.write(line);
      } catch (_) {
        // A broken log stream must never take the bridge down.
      }
    }
  };

  return {
    info: (message) => write('info', message),
    warn: (message) => write('warn', message),
    error: (message) => write('error', message),
    debug: (message) => write('debug', message),
    close: () => {
      if (stream) {
        try {
          stream.end();
        } catch (_) {
          // Ignore.
        }
      }
    },
  };
}

module.exports = { createLogger };
