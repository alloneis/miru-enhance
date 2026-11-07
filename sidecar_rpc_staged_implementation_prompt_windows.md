# Sidecar RPC Bridge (Dart <-> Node.js) — Authoritative Staged Implementation Prompt for Windows

> 分阶段实施 Prompt (Windows). Treat every "MUST", "MUST NOT", and "Gate" in
> this document as a hard requirement. This prompt was written after direct
> verification against `miru-ehence` on the target Windows 11 machine; the
> findings under "Verified baseline" are evidence, not assumptions.

## 0. Mission

Implement a production-ready sidecar Node.js process that Miru's QuickJS
extensions can call from Dart, specifically for:

1. TLS/JA3/JA4-aware HTTP (`tlsFetch`);
2. real-browser anti-bot rendering and Turnstile/5s-shield handling (`browser*`);
3. authenticated rotating proxy chaining (`proxy*`);
4. an explicitly restricted custom module runner (`module.run`).

The default network path (`Extension.request` -> `dio`) and the existing
WebView2 `browserRender`/`solveCaptcha` path must remain the defaults. The
sidecar is an explicit, opt-in fallback: extension code calls `Extension.nodeCall`
or `callNode(...)`; the existing APIs must not be silently rerouted.

Scope of this prompt: Windows desktop. The client interface must be written so
Android/remote can be added later, but do not pretend `Process.start('node')`
works in a normal Android APK (it does not; a libnode native plugin or a remote
service would be required). On non-Windows platforms the bridge returns a clean
`UnsupportedError`/no-op and the current behavior remains.

## 1. Verified baseline (do not re-implement or re-verify)

Environment as observed on 2026-11-07:

| Item | Verified value |
| --- | --- |
| OS | Windows 11 Pro, build 26100 |
| Node | v24.13.1, Krypton LTS, `D:\nvm4w\nodejs\node.exe` |
| npm | 11.8.0 |
| Flutter / Dart | 3.47.2 stable / Dart 3.13.2, windows_x64 |
| JS runtime | `flutter_js` 0.8.7, `QuickJsRuntime2`, `quickjs_c_bridge.dll` |
| Browsers | Chrome 157 (`C:\Program Files\Google\Chrome\Application\chrome.exe`), Edge 156, WebView2 156 |
| Long paths | `HKLM\SYSTEM\CurrentControlSet\Control\FileSystem\LongPathsEnabled = 1` |

Repo facts the implementation must respect:

- `lib/data/services/extension_service.dart` creates `QuickJsRuntime2` on
  Windows/Android and `JavascriptCoreRuntime` on Linux. It registers
  `runtime.onMessage(...)` handlers around lines 393-414 and Linux
  `DartBridge` handlers around lines 416-438.
- The injected QuickJS prelude has two branches: Linux/JavascriptCore starts
  around line 537 (`class Extension`), Windows/QuickJS starts around line 755.
- `lib/utils/request.dart` installs a global `flutter_socks_proxy`
  `HttpOverrides`. Loopback RPC MUST NOT use the app-wide `dio`; use an
  isolated `dart:io HttpClient` with `findProxy = (_) => 'DIRECT'`.
- `lib/views/pages/main_page.dart` already mixes in `WindowListener`; add
  `onWindowClose` cleanup there.
- Release packaging is `inno_setup.iss`; the Flutter bundle is
  `build/windows/x64/runner/Release/`.

Live verification evidence:

- `impit@0.14.8` installed and fetched `https://example.com` successfully on
  this Node build; its `impit-node.win32-x64-msvc.node` N-API binary works.
- `proxy-chain@3.0.1` started and stopped a loopback server successfully.
- `puppeteer-real-browser@1.4.4` launched Chrome 157 headless-new with a
  temporary profile and loaded `https://example.com` successfully.
- TLS fingerprint test against `https://tls.peet.ws/api/all`:
  - Node 24 native fetch: `JA4=t13d5212h1_b262b3658495_8e6e362c5eac`
  - `got-scraping` 4.2.2: `JA4=t13d1513h2_8daaf6152771_ff9cead5a15b`
  - `impit` with `browser: "chrome"`: `JA4=t13d1516h2_8daaf6152771_02713d6af862`
  `got-scraping` shapes some TLS settings but is EOL and is not a full/current
  impersonation solution; `impit` is its official recommended successor.
- `proxy-chain` with `verbose: true` wrote `ProxyServer[port]: ...` lines to
  **stdout** before/after our own marker. This is a concrete instance of the
  stdio-pollution hazard in the original proposal.
- Orphan test through Dart `Process.kill`:
  - a normal (non-detached) Node grandchild was killed when its Node parent was
    terminated (libuv's global Job Object behavior);
  - a `detached: true` grandchild survived.
  Therefore Node must never spawn browser/proxy children `detached: true`, and
  the lifecycle design below must still cover the case where assignment to the
  job fails.
- `nodejs.org` was not reachable from this machine (TLS handshake failure);
  `https://npmmirror.com/mirrors/node/` was reachable. The runtime fetch script
  MUST support a mirror.

## 2. Verdict on the user proposal and required corrections

| Proposal element | Verdict | Correction |
| --- | --- | --- |
| Sidecar Node process called from Dart | Valid | Windows-only MVP; explicit opt-in, not a silent replacement of `dio` |
| JSON-RPC 2.0 | Valid | Keep JSON-RPC 2.0, but transport it over loopback HTTP, not stdout |
| Stdio on Windows | Fragile | Use stdout only for one-time handshake + logging; see section 3 |
| `got-scraping` for TLS/JA3/JA4 | Not adequate | Replace with `impit@0.14.8`; do not add `got-scraping` |
| `puppeteer-real-browser` | Works but risky | Pin 1.4.4, treat as archived, isolate behind a provider interface |
| `proxy-chain` | Valid | Keep pinned 3.0.1; only for browser proxy auth/rotation; `impit` takes `proxyUrl` directly |
| `runCustomModule` | Dangerous | Restrict to allowlisted, isolated worker modules; no arbitrary `require`/eval |
| `Process.start('node', ...)` | Fragile in Release | Resolve/bundle an absolute `node.exe`; never `runInShell: true` |
| Android localhost HTTP | Not in MVP | Client interface only; Android needs libnode/remote service later |

### 2.1 Transport decision

MUST use **HTTP + JSON-RPC 2.0 on `127.0.0.1`**, with:

- Node binds an OS-assigned port (`port: 0`);
- Node prints exactly one handshake line to stdout containing a random
  one-time marker supplied by Dart and the bound port;
- Dart scans stdout only until that marker line, then speaks HTTP;
- all subsequent Node logs go to stderr or the Miru log stream.

Why not stdio as the RPC channel:

1. Dependencies such as `proxy-chain` demonstrably `console.log` to stdout.
2. Node warnings are stderr, but library banners/logs/`process.emitWarning`
   paths are not uniformly controllable, and native addons can write fd 1.
3. Large bodies require framing (content-length/NDJSON); stdout interleaving
   still corrupts the stream regardless of framing.
4. Dart cannot create a clean extra protocol fd for a child on Windows
   (`Process.start` exposes only stdin/stdout/stderr), so a dedicated
   out-of-band channel would still have to be HTTP or a named pipe.

Named pipes are the Windows-native alternative and Node does support
`net.createServer({ path: '\\\\.\\pipe\\...' })`, but Dart has no named-pipe
API in `dart:io`; implementing asynchronous `CreateFile/ReadFile/WriteFile`
FFI is unnecessary complexity when a token-protected loopback HTTP server is
already required for the future Android/remote path.

### 2.2 Lifecycle decision

MUST combine, in order of strength:

1. `ProcessStartMode.normal` (never detached) so Dart holds stdin/stdout/stderr.
2. Node watches stdin EOF: `process.stdin.on('end')` runs shutdown and exits.
   When Miru exits or crashes, Windows closes the parent-held pipe handles and
   Node gets EOF even if no graceful RPC was sent.
3. Node watches its parent PID (passed via argv) every 1-2 s and exits on
   `ESRCH`; this covers unusual handle lifetime cases. Accept a small PID-reuse
   risk, mitigated by the stdin EOF guard and stale-pid sweep.
4. Rely on Node/libuv's global Job Object for non-detached Node children, but
   do not rely on it for detached grandchildren.
5. Add an optional Dart `win32` Job Object with
   `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` around the Node PID (Stage 6).
6. Graceful path: Dart calls `system.shutdown`, waits briefly, then
   `process.kill()`; if the process is still alive, run
   `taskkill /PID <pid> /T /F` as a last resort.
7. Startup orphan sweep: Node owns a single-instance lock/pid file; if the
   lock exists but the recorded process is gone, kill any tree with the stale
   pid, then restart.

`Process.kill(ProcessSignal.sigterm)` on Windows is effectively
`TerminateProcess`; Node never receives a catchable SIGTERM. The graceful
shutdown therefore must be the `system.shutdown` RPC.

### 2.3 QuickJS integration decision

Add one Dart handler and one injected helper; do not try to make Node appear as
an in-process QuickJS module.

- Dart: `runtime.onMessage('nodeCall', jsNodeCall)` on QuickJS and
  `handleDartBridge('nodeCall$className', jsNodeCall)` on Linux.
- Injected prelude: `callNode(action, payload)` and
  `Extension.nodeCall(action, payload)`.
- `jsNodeCall` returns a `Future<dynamic>`; flutter_js converts it to a JS
  Promise (`_dartToJs` has a `Future` branch), so `await` works in QuickJS.
- JSON-RPC transport errors throw `NodeBridgeException` (JS promise rejection);
  HTTP status/challenge pages from the target site are normal results.

## 3. Target layout and wire contract

### 3.1 Files

```text
node_bridge/
  package.json                      # type: module, exact deps
  package-lock.json                 # committed
  index.js                          # entry: env/argv parsing, lifecycle, server
  src/
    config.js                       # token, port, work dir, parent pid, limits
    logger.js                       # stderr/file only, never stdout
    rpc.js                          # JSON-RPC dispatch + error mapping
    server.js                       # 127.0.0.1 HTTP server, auth, size limits
    fingerprint.js                  # impit session/cookie-jar factory
    proxy_pool.js                   # proxy-chain rotation
    browser_provider.js             # puppeteer-real-browser provider
    module_runner.js                # allowlisted worker_threads runner
    shutdown.js                     # stdin EOF, parent watch, shutdown hooks
  scripts/
    fetch_node_runtime.ps1          # pinned Node zip + SHA256 + mirror
    self_check.mjs                  # no-network startup/health self-test
  test/                             # node --test unit tests
  runtime/win-x64/node.exe          # generated; gitignored
  node_modules/                     # generated; gitignored

lib/utils/node_bridge.dart          # Dart client + process manager
lib/utils/node_bridge_exception.dart
lib/utils/node_bridge_win32_job.dart # optional Stage 6 FFI helper
test/node_bridge_transport_test.dart
test/node_bridge_process_lifecycle_test.dart
test/sidecar_quickjs_integration_test.dart
```

`lib/utils/node_bridge.dart` follows the user's suggested location; service
state and FFI helpers stay in separate files to keep the file reviewable.

### 3.2 HTTP/JSON-RPC contract (normative)

Transport:

- `POST http://127.0.0.1:<port>/rpc`
- Headers: `Authorization: Bearer <random-token>`, `Content-Type: application/json`,
  `X-Miru-Bridge: 1`.
- Body is one JSON-RPC 2.0 request. Response is one JSON-RPC 2.0 response.
- Node rejects any request missing a valid token with HTTP 401 and no protocol
  response; compare the token with `crypto.timingSafeEqual`.
- Max request body 32 MiB. Return HTTP 413 above the limit.
- `GET /health` (token required): `{status:"ok", version:1, node:"24.13.1",
  pid, uptimeMs, running:[...]}`.

Methods (version `1`):

| Method | Purpose | Notes |
| --- | --- | --- |
| `system.ping` | liveness | |
| `system.version` | negotiate schema version | client MUST call after handshake |
| `system.shutdown` | graceful exit | drain, close browser/proxy, exit 0 |
| `tlsFetch` | impit HTTP | see params below |
| `proxy.start` | local auth proxy | returns `{port}` |
| `proxy.stop` | stop local proxy | |
| `proxy.setPool` | replace upstream pool | validate non-empty |
| `browser.render` | render page, return HTML/cookies | single-flight queue |
| `browser.close` | close active browser session | |
| `module.run` | restricted worker module | allowlist only |

`tlsFetch` params:

```json
{
  "url": "https://...",
  "method": "GET",
  "headers": {},
  "body": null,
  "binary": false,
  "browser": "chrome",
  "sessionId": "com.example.extension",
  "proxyUrl": "http://user:pass@host:port",
  "timeoutMs": 15000,
  "followRedirects": true,
  "maxBodyBytes": 8388608
}
```

`tlsFetch` result:

```json
{
  "status": 200,
  "statusText": "OK",
  "url": "final-url-after-redirects",
  "headers": {},
  "cookies": [],
  "body": "...",
  "bodyEncoding": "utf8",
  "elapsedMs": 123
}
```

`binary: true` returns `bodyEncoding: "base64"`. Body limits/timeouts are
enforced in both Node and Dart. `sessionId` selects a per-session `tough-cookie`
cookie jar supplied to `impit` (`cookieJar` option); no `sessionId` means no
cookie persistence.

`browser.render` result MUST match the existing `BrowserRenderResult` JSON:
`{success, html, cookies, currentUrl, jsResult, error}`. Cookies MUST be
returned and the Dart integration MUST persist them through
`MiruRequest.setCookie(...)`, matching `browser_web_view_service.dart`.

JSON-RPC errors:

```json
{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"...","data":{}}}
```

Reserve standard codes (`-32700`, `-32600`, `-32601`, `-32602`, `-32603`);
use `-32000` for runtime/WAF/browser errors and `-32001` for timeout/cancel.

## 4. Staged implementation

Every stage is a merge-safe, compilable increment. Do not proceed past a failed
gate. Preserve the existing untracked `*_prompt.txt` files and do not reformat
unrelated code.

### Stage 0 — Scaffold and pinned dependencies

Objective: a runnable Node project with no app behavior change.

1. Create `node_bridge/package.json`:

```json
{
  "name": "miru-node-bridge",
  "private": true,
  "type": "module",
  "engines": { "node": ">=20.11" },
  "dependencies": {
    "impit": "0.14.8",
    "proxy-chain": "3.0.1",
    "puppeteer-real-browser": "1.4.4"
  },
  "scripts": {
    "start": "node index.js",
    "test": "node --test test/",
    "self-check": "node scripts/self_check.mjs"
  }
}
```

2. `npm install` in `node_bridge/`, then commit `package-lock.json`.
   MUST use exact versions, not caret ranges. MUST NOT add `got-scraping`.
3. Create `node_bridge/scripts/fetch_node_runtime.ps1`:
   - `$Version = "24.13.1"`;
   - default URL `https://npmmirror.com/mirrors/node/v24.13.1/node-v24.13.1-win-x64.zip`
     with `-Mirror` override;
   - expected SHA256
     `fba577c4bb87df04d54dd87bbdaa5a2272f1f99a2acbf9152e1a91b8b5f0b279`
     (re-check against official `SHASUMS256.txt` when reachable);
   - extract only `node.exe` plus `LICENSE` into
     `node_bridge/runtime/win-x64/`;
   - fail the build on checksum mismatch.
4. Add `.gitignore` entries for `node_bridge/node_modules/` and
   `node_bridge/runtime/`.
5. `node_bridge/scripts/self_check.mjs`: import all three dependencies, start
   and stop a loopback proxy-chain server, and print `SELF_CHECK_OK`.

Gate:

```powershell
cd node_bridge
npm ci
npm run self-check
npm test
```

### Stage 1 — Node service: loopback HTTP, JSON-RPC, `tlsFetch`, lifecycle

Objective: a secure, debuggable Node server usable without Dart.

MUST:

- parse `--parent-pid`, `--work-dir`, `--port` and env `MIRU_BRIDGE_TOKEN`,
  `MIRU_BRIDGE_READY_TOKEN`;
- bind `http.createServer` to `127.0.0.1`, `port: 0`;
- set `server.requestTimeout`, `server.headersTimeout`, `server.keepAliveTimeout`
  and a JSON body size limit;
- enforce Bearer token on every endpoint including `/health`;
- never write protocol data to stdout except the single
  `MIRU_BRIDGE_READY_<readyToken> {"port":<port>}\n` line, flushed with
  `process.stdout.write`;
- route all diagnostics through a logger that writes stderr and, when
  `--log-file` is supplied, a file; never `console.log`;
- implement `system.*`, `tlsFetch`, `rpc.cancel` by request id, and unknown
  method/error mapping;
- keep one `Impit` instance per `(browser, sessionId)` and one `CookieJar` per
  `sessionId`; persist cookies to a file only if `--persist-session` is set;
- cap response bodies and enforce `AbortController` cancellation;
- install `shutdown.js`: stdin EOF listener, parent PID poll, `SIGINT`/`SIGTERM`
  handlers on POSIX-only, and a final `process.exit(0/1)` deadline;
- log `node --version`, module versions, port, and PID at startup.

MUST NOT:

- start `proxy-chain` with `verbose: true`;
- bind `0.0.0.0` or `::` for the RPC server;
- allow arbitrary redirect targets/body types to bypass limits.

Tests (Node `node --test`, no Dart):

- token missing -> 401; wrong token -> 401;
- unknown method -> `-32601`; bad params -> `-32602`;
- oversized body -> 413;
- `tlsFetch` against a local mock HTTP server (no external network) verifies
  headers/body/cookies and timeout;
- stdin EOF causes clean exit;
- parent PID dead causes exit;
- `system.shutdown` returns then exits 0.

Gate: all tests pass; running `node index.js --self-test` exits 0.

### Stage 2 — Dart client and process manager

Objective: `lib/utils/node_bridge.dart` with no QuickJS wiring yet.

MUST:

1. Resolve the node executable in this order:
   a. `MIRU_NODE_BRIDGE_NODE` env override;
   b. bundled `node_bridge/runtime/win-x64/node.exe`;
   c. `node_bridge` relative to `Platform.resolvedExecutable` directory;
   d. `node_bridge` relative to `Directory.current` (Debug convenience);
   e. `node.exe` found by manually scanning `Platform.environment['PATH']`
      entries, then `where.exe node`.
   `MIRU_NODE_BRIDGE_DIR` overrides the bridge directory. Never rely on the
   PATH alone in Release.
2. Start with `Process.start(absoluteNodePath, [...], mode: ProcessStartMode.normal,
   runInShell: false)`. Pass `--parent-pid <Platform.pid>`, `--work-dir <app
   cache dir>`, and random `MIRU_BRIDGE_TOKEN`/`MIRU_BRIDGE_READY_TOKEN`.
3. Drain `stdout` and `stderr` as UTF-8 streams immediately (do not let pipe
   buffers fill). Write logs through `MiruLog`; scan stdout lines for the
   ready marker with a startup timeout (default 15 s, configurable).
4. Use a dedicated `dart:io HttpClient` with:
   `client.findProxy = (_) => 'DIRECT';`
   Do not use the app-wide `dio` or `HttpOverrides`-affected client.
5. Implement:

```dart
Future<dynamic> call(
  String method,
  Map<String, dynamic> params, {
  Duration? timeout,
  void Function()? onCancelRequest,
});
Future<void> shutdown({Duration timeout = const Duration(seconds: 3)});
```

6. On JSON-RPC `error`, throw `NodeBridgeException(code, message, data)`.
7. On `system.shutdown` timeout, kill the process; if still alive after a
   short wait, run `taskkill /PID <pid> /T /F` with fixed args (no shell).
8. Implement startup stale-pid sweep and a single-flight start lock.
9. Degrade cleanly when Node/Chrome are absent: log, return a typed
   `NodeBridgeUnavailableException`, and never crash the app.

Windows process-manager tests (`test/node_bridge_process_lifecycle_test.dart`):

- startup handshake completes with a free port;
- two concurrent `ensureStarted` calls produce one process;
- malformed/stdout-garbage before the ready marker does not break startup;
- cancellation aborts the pending Dart HTTP request;
- `shutdown()` leaves no `node.exe` with the bridge pid;
- killed process is restarted on the next `call`.

Gate: `flutter test test/node_bridge_transport_test.dart
test/node_bridge_process_lifecycle_test.dart` passes on Windows.

### Stage 3 — QuickJS integration

Objective: `Extension.nodeCall(action, payload)` works in existing extensions
on both QuickJS and JavascriptCore prelude branches.

Implementation points in `lib/data/services/extension_service.dart`:

1. Add the handler near the other message handlers:

```dart
Future<dynamic> jsNodeCall(dynamic args) async {
  final list = args is List ? args : const <dynamic>[];
  final action = list.isNotEmpty ? list[0]?.toString() ?? '' : '';
  final payload = list.length > 1 && list[1] is Map
      ? Map<String, dynamic>.from(list[1] as Map)
      : <String, dynamic>{};
  return await NodeBridge.instance.call(action, payload);
}
```

2. Register:

```dart
runtime.onMessage('nodeCall', (args) => jsNodeCall(args));
// Linux branch:
handleDartBridge('nodeCall$className', jsNodeCall);
```

3. Inject in the QuickJS (non-Linux) prelude:

```js
async function callNode(action, payload) {
  return await sendMessage(
    "nodeCall",
    JSON.stringify([action, payload || null])
  );
}
```

4. Inject in the Linux/JavascriptCore prelude:

```js
async function callNode(action, payload) {
  const raw = await handlePromise(
    "nodeCall$className",
    JSON.stringify([action, payload || null])
  );
  try { return JSON.parse(raw); } catch (e) { return raw; }
}
```

5. Add to both `class Extension` definitions:

```js
async nodeCall(action, payload) {
  return await callNode(action, payload);
}
```

Optional convenience only (do not reroute `request`):

```js
async nodeRequest(url, options) {
  const res = await callNode("tlsFetch", {
    url, ...options
  });
  if (res && typeof res === "object" && "body" in res) return res.body;
  return res;
}
```

Tests:

- `test/sidecar_quickjs_integration_test.dart`: create `QuickJsRuntime2`
  (reuse the `quickjs_c_bridge.dll` preload pattern from existing tests),
  register a stub `nodeCall` handler or the real bridge, evaluate
  `await callNode('system.ping', {})`, assert the Promise resolves and errors
  propagate as rejections.

Gate: `flutter test test/sidecar_quickjs_integration_test.dart` passes and an
existing extension still loads with zero bridge started (lazy behavior).

### Stage 4 — Browser bypass, proxy pool, and restricted module runner

Objectives:

- `browser.render` uses `puppeteer-real-browser` behind a provider interface:
  `connect({headless, turnstile, customConfig, proxy, connectOption})`.
- Chrome path detection order: explicit param -> `chrome-launcher` defaults ->
  Edge fallback. Never silently download a browser at runtime.
- Use one browser session at a time (single-flight); queue or reject
  concurrent `browser.render` calls rather than launching N Chromes.
- `browser.close` must call `browser.close()`, rely on `chrome-launcher.kill()`
  plus `tree-kill` in the `disconnected` handler, and remove the temporary
  profile only after the process tree is gone.
- `proxy.setPool` accepts validated `http(s)://`, `socks4://`, `socks5://`
  upstream URLs; `proxy.start` starts one loopback server with
  `host: "127.0.0.1", port: 0, verbose: false` and a `prepareRequestFunction`
  that rotates upstreams per connection. Return the local port to Dart.
- `module.run`: execute only allowlisted built-in module names in a
  `worker_threads` Worker with `resourceLimits` (`maxOldGenerationSizeMb`,
  `maxYoungGenerationSizeMb`, `stackSizeMb`) and a hard timeout. The worker
  gets no filesystem/network access unless explicitly declared. Reject
  `require(path)`, `eval`, `Function`, and unknown modules. Output must be
  JSON-serializable.

Acceptance tests:

- Node unit tests for proxy rotation and module sandbox rejection;
- one optional integration test for `browser.render` against a local `data:`
  page or `https://example.com` marked `@Tags(['browser'])` so CI can skip it;
- Turnstile behavior is best-effort: detect a returned challenge page and
  surface it in `BrowserRenderResult.success: false` with a descriptive error,
  leaving the existing interactive `solveCaptcha` WebView2 flow as fallback.

Gate: browser/proxy tests pass when Chrome is present; zero browser tests pass
without Chrome (no false red).

### Stage 5 — Windows packaging and release verification

Requirements:

1. `inno_setup.iss` adds, after the existing `data` rule:

```iss
Source: ".\node_bridge\*"; DestDir: "{app}\node_bridge"; \
  Flags: ignoreversion recursesubdirs createallsubdirs
```

2. Add a Release-only CMake install (optional but preferred so
   `flutter build windows` output is self-contained):

```cmake
install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/../node_bridge"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/node_bridge"
  CONFIGURATIONS Release
  COMPONENT Runtime)
```

   Do not add this for Debug; Debug resolves the repo directory and avoids
   copying `node_modules` on every hot reload.
3. The release pipeline runs `scripts/fetch_node_runtime.ps1` and
   `npm ci --omit=dev` before `flutter build windows` and Inno packaging.
4. Verify both layouts:

```powershell
# Debug: developer machine has Node on PATH
flutter run -d windows
# Release:
flutter build windows
node_bridge\scripts\self_check.mjs
# start installed miru.exe, invoke tlsFetch from a debug extension,
# close the app, then verify no node.exe/chrome.exe remains:
Get-Process node,chrome -ErrorAction SilentlyContinue
```

5. Bundle size decision: node_modules for the three pinned packages is about
   68 MB uncompressed plus the Node runtime. If this is unacceptable, make the
   bridge an optional, checksum-verified download instead of removing
   lifecycle guarantees. Do not silently shrink dependencies by deleting
   `node_modules` after install.
6. Document `MIRU_NODE_BRIDGE_DIR`/`MIRU_NODE_BRIDGE_NODE` for portable
   development and troubleshooting.

Gate: installed Miru starts, `tlsFetch` works, close/crash leaves no orphan,
uninstall removes `node_bridge`.

### Stage 6 — Hardening, observability, and rollback

Add:

- Dart `win32` Job Object helper (`CreateJobObject`, `SetInformationJobObject`
  with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`, `AssignProcessToJobObject`) as an
  extra crash guarantee. Treat `ERROR_ACCESS_DENIED` as non-fatal and fall back
  to the stdin-EOF watch.
- structured bridge log lines: request id, method, duration, status/error,
  fingerprint profile, proxy id; redact proxy credentials and cookies.
- health/debug surface in the existing Debug page (do not introduce new
  navigation); show version, pid, endpoint, uptime, and last error.
- egress policy hook: allow the host app to deny loopback/private targets from
  the bridge if a future setting requires it; do not block normal extension
  domains by default.
- dependency update policy: exact pins, lockfile review, fingerprint re-baseline
  against `tls.peet.ws` (or an equivalent endpoint) when `impit` changes.
- documentation: extension API (`Extension.nodeCall`), method reference,
  security model, packaging, and troubleshooting.

## 5. Non-negotiable pitfalls

- Never parse stdout as a persistent JSON-RPC stream.
- Never set `verbose: true` on proxy-chain.
- Never use `ProcessStartMode.detached`.
- Never use `runInShell: true` for node/taskkill.
- Always drain both stdout and stderr.
- Always bind the RPC server to loopback and require a per-process random token.
- Never expose raw `require`/`eval` to extension-supplied `module.run` input.
- Never route loopback RPC through Miru's global SOCKS/HTTP proxy.
- Never block the UI isolate on a cold Node start longer than the configured
  timeout.
- Keep existing `dio`/WebView2 paths unchanged unless an extension explicitly
  opts into the bridge.

## 6. Acceptance checklist (all must be true before delivery)

1. `npm ci` in `node_bridge` is reproducible from `package-lock.json`.
2. Node self-check and unit tests pass.
3. Dart transport/lifecycle tests pass.
4. QuickJS `await Extension.nodeCall('system.ping', {})` resolves; an error
   rejects.
5. `tlsFetch` returns target-site status/body and does not throw on HTTP 4xx/5xx.
6. Browser render returns the existing `BrowserRenderResult` JSON shape and
   synchronizes cookies back into Miru.
7. Normal close and forced crash tests leave no `node.exe`/Chrome orphans.
8. Debug and Release path resolution both work.
9. Installer/uninstaller contain and remove the bridge.
10. No unrelated files were reformatted and no `got-scraping` dependency was
    added.

## 7. Rollback

The bridge is opt-in, so rollback is a code-level revert plus removal of:

- `runtime.onMessage('nodeCall', ...)` / `handleDartBridge('nodeCall...')`;
- the injected `callNode` helpers;
- `lib/utils/node_bridge*.dart`;
- `node_bridge/` packaging rules in `inno_setup.iss` and
  `windows/CMakeLists.txt`.

Existing extension execution, dio requests, and WebView2 rendering continue to
work unchanged after rollback.
