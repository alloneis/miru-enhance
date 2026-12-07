'use strict';

/// Robust sidecar lifecycle:
///   1. stdin EOF - when Miru exits or crashes, Windows closes the inherited
///      pipe handles and Node receives `end`/`close` even without a graceful
///      `system.shutdown` RPC.
///   2. Parent-PID polling every two seconds catches unusual handle lifetime
///      cases (a small PID-reuse risk is accepted; stdin EOF remains primary).
///   3. SIGINT/SIGTERM handlers give POSIX hosts a clean exit path.
function setupShutdown({
  parentPid = null,
  standalone = false,
  logger = console,
  shutdown,
}) {
  let exited = false;

  const exitNow = (reason) => {
    if (exited) {
      return;
    }
    exited = true;
    try {
      if (reason) {
        logger.info(`bridge exiting: ${reason}`);
      }
    } catch (_) {
      // Ignore.
    }
    if (typeof shutdown === 'function') {
      try {
        const result = shutdown();
        if (result && typeof result.then === 'function') {
          result.catch(() => process.exit(0));
        }
        return;
      } catch (_) {
        // Fall through to a hard exit.
      }
    }
    process.exit(0);
  };

  if (!standalone) {
    process.stdin.resume();
    process.stdin.on('end', () => exitNow('stdin ended'));
    process.stdin.on('close', () => exitNow('stdin closed'));
    process.stdin.on('error', (err) => {
      if (err && (err.code === 'EPIPE' || err.code === 'ECONNRESET')) {
        exitNow('stdin pipe broken');
      }
    });
  }

  const parentId = Number.parseInt(String(parentPid), 10);
  let checkingParent = false;
  const checkParent = () => {
    if (!Number.isInteger(parentId) || parentId <= 0 || checkingParent) {
      return;
    }
    checkingParent = true;
    try {
      process.kill(parentId, 0);
    } catch (err) {
      if (err && err.code === 'ESRCH') {
        exitNow(`parent process ${parentId} is gone`);
      }
      // EPERM means the process still exists.
    } finally {
      checkingParent = false;
    }
  };
  const timer = setInterval(checkParent, 2000);
  if (timer.unref) {
    timer.unref();
  }

  process.on('SIGINT', () => exitNow('SIGINT'));
  process.on('SIGTERM', () => exitNow('SIGTERM'));

  return () => {
    clearInterval(timer);
  };
}

module.exports = { setupShutdown };
