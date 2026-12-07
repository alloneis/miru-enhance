import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/mobile_js_bridge_fallback.dart';
import 'package:miru_app/utils/node_bridge_exception.dart';
import 'package:path/path.dart' as path;

/// Cross-platform Node.js / JS Sidecar RPC bridge powering `vm.exec`, `vm.eval`,
/// `tlsFetch`, and `browser.render` across Windows, Linux, macOS, and Android.
///
/// Execution tiers:
/// 1. Remote / Termux / LAN RPC endpoint when configured via Settings
///    (`SettingKey.nodeBridgeUrl` / `MIRU_NODE_BRIDGE_URL`).
/// 2. Managed local `node` child process spawned over loopback HTTP with
///    one-shot stdout token handshake.
/// 3. Built-in mobile fallback engine ([MobileJsBridgeFallback]) on Android/iOS
///    (or when [allowInProcessFallback] is enabled) so extensions calling
///    `this.execJs`, `this.evalNode`, or `this.nodeCall` work out of the box
///    on Android without requiring a separate Node binary.
class NodeBridge {
  NodeBridge._();

  static final NodeBridge instance = NodeBridge._();

  static const Duration _defaultStartupTimeout = Duration(seconds: 15);
  static const Duration _defaultCallTimeout = Duration(seconds: 30);
  static const String _readyMarkerPrefix = 'MIRU_BRIDGE_READY_';

  /// Allows tests on desktop to opt into the mobile in-process fallback when no
  /// local sidecar or remote endpoint is configured. Enabled automatically on
  /// Android and iOS.
  bool allowInProcessFallback = false;

  Process? _process;
  HttpClient? _client;
  int? _port;
  String? _token;
  Future<void>? _startFuture;
  int _nextRequestId = 1;
  bool _markedDead = false;
  bool _shuttingDown = false;

  /// Whether the managed local sidecar finished its startup handshake and is
  /// still alive.
  bool get isRunning =>
      _process != null && _port != null && _token != null && !_markedDead;

  /// The loopback port the local bridge is listening on, once started.
  int? get port => _port;

  /// The pid of the managed `node` process, once started.
  int? get processId => _process?.pid;

  bool get _shouldFallbackInProcess =>
      Platform.isAndroid || Platform.isIOS || allowInProcessFallback;

  /// Resolves an explicitly configured remote / Termux / LAN Node Bridge URL
  /// (for example `http://127.0.0.1:19820` or `http://192.168.1.10:19820`).
  ({Uri rpcUri, String? token})? _resolveRemoteEndpoint() {
    String rawUrl = Platform.environment['MIRU_NODE_BRIDGE_URL']?.trim() ?? '';
    String rawToken =
        Platform.environment['MIRU_NODE_BRIDGE_TOKEN']?.trim() ?? '';

    if (rawUrl.isEmpty) {
      try {
        final storedUrl = MiruStorage.getSetting(SettingKey.nodeBridgeUrl);
        if (storedUrl is String) {
          rawUrl = storedUrl.trim();
        }
        final storedToken = MiruStorage.getSetting(SettingKey.nodeBridgeToken);
        if (rawToken.isEmpty && storedToken is String) {
          rawToken = storedToken.trim();
        }
      } catch (_) {
        // MiruStorage is not initialized in standalone unit tests.
      }
    }

    if (rawUrl.isEmpty) {
      return null;
    }

    var normalized = rawUrl;
    if (!normalized.startsWith('http://') &&
        !normalized.startsWith('https://')) {
      normalized = 'http://$normalized';
    }
    final parsed = Uri.tryParse(normalized);
    if (parsed == null || parsed.host.isEmpty) {
      return null;
    }
    final rpcPath = (parsed.path.isEmpty || parsed.path == '/')
        ? '/rpc'
        : (parsed.path.endsWith('/rpc')
            ? parsed.path
            : '${parsed.path.replaceAll(RegExp(r'/+$'), '')}/rpc');
    return (
      rpcUri: parsed.replace(path: rpcPath),
      token: rawToken.isEmpty ? null : rawToken,
    );
  }

  /// Starts the local sidecar process exactly once. Concurrent callers share
  /// the same startup attempt and never spawn duplicate processes.
  Future<void> ensureStarted({
    Duration startupTimeout = _defaultStartupTimeout,
  }) async {
    if (isRunning) {
      return;
    }
    final pending = _startFuture;
    if (pending != null) {
      await pending;
      return;
    }

    final completer = Completer<void>();
    _startFuture = completer.future;
    try {
      await _start(startupTimeout);
      if (!completer.isCompleted) {
        completer.complete();
      }
    } catch (error, stackTrace) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
      rethrow;
    } finally {
      if (identical(_startFuture, completer.future)) {
        _startFuture = null;
      }
    }
  }

  /// Sends one JSON-RPC 2.0 request and returns its `result`.
  ///
  /// Routes to:
  /// 1. Configured remote/Termux/LAN RPC endpoint if set
  /// 2. Local managed `node` sidecar process
  /// 3. Built-in mobile engine ([MobileJsBridgeFallback]) on Android/iOS when
  ///    no external Node daemon is available
  Future<dynamic> call(
    String method,
    Map<String, dynamic> params, {
    Duration? timeout,
  }) async {
    final remote = _resolveRemoteEndpoint();
    if (remote != null) {
      return _sendJsonRpc(
        rpcUri: remote.rpcUri,
        token: remote.token,
        method: method,
        params: params,
        timeout: timeout,
      );
    }

    try {
      return await _callOnce(method, params, timeout: timeout);
    } on NodeBridgeUnavailableException {
      if (_shouldFallbackInProcess) {
        return MobileJsBridgeFallback.instance.dispatch(
          method,
          params,
          timeout: timeout,
        );
      }
      rethrow;
    } on SocketException catch (error) {
      MiruLog.w('NodeBridge: transport failure for $method ($error); '
          'restarting sidecar');
      await _restart();
      return _callOnce(method, params, timeout: timeout);
    } on HttpException catch (error) {
      MiruLog.w('NodeBridge: transport failure for $method ($error); '
          'restarting sidecar');
      await _restart();
      return _callOnce(method, params, timeout: timeout);
    }
  }

  /// Gracefully stops the sidecar via `system.shutdown`, falling back to a
  /// hard process kill when the RPC or process exit does not happen in time.
  Future<void> shutdown({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    MobileJsBridgeFallback.instance.clearCache();
    if (_shuttingDown) {
      return;
    }
    _shuttingDown = true;
    final process = _process;
    try {
      if (process != null && !_markedDead && _port != null) {
        try {
          await _callOnce(
            'system.shutdown',
            const <String, dynamic>{},
            timeout: timeout,
          );
        } catch (error) {
          MiruLog.w('NodeBridge: graceful shutdown failed: $error');
        }
        await _waitForExit(process, timeout);
      }
    } finally {
      _safeKill(process);
      _reset();
      _shuttingDown = false;
    }
  }

  Future<void> _start(Duration startupTimeout) async {
    final nodePath = _resolveNodeExecutable();
    if (nodePath == null) {
      MiruLog.w(
        'NodeBridge: node executable not found. Set MIRU_NODE_BRIDGE_NODE, '
        'configure Node RPC URL in Settings, or add Node.js to PATH.',
      );
      throw NodeBridgeUnavailableException(
        'node executable was not found; the Node sidecar cannot start',
      );
    }
    final indexPath = _resolveBridgeEntry();
    if (indexPath == null) {
      MiruLog.w(
        'NodeBridge: node_bridge/index.js not found. '
        'Set MIRU_NODE_BRIDGE_DIR to the bridge directory.',
      );
      throw NodeBridgeUnavailableException(
        'node_bridge/index.js was not found',
      );
    }

    final token = _randomToken();
    final readyToken = _randomToken();
    final environment = Map<String, String>.from(Platform.environment)
      ..['MIRU_BRIDGE_TOKEN'] = token
      ..['MIRU_BRIDGE_READY_TOKEN'] = readyToken;

    Process process;
    try {
      process = await Process.start(
        nodePath,
        [
          indexPath,
          '--parent-pid',
          '$pid',
          '--work-dir',
          _resolveWorkDir(),
        ],
        mode: ProcessStartMode.normal,
        runInShell: false,
        workingDirectory: path.dirname(indexPath),
        environment: environment,
      );
    } catch (error) {
      MiruLog.w('NodeBridge: failed to launch node: $error');
      throw NodeBridgeUnavailableException(
        'Failed to launch node: $error',
      );
    }

    final portCompleter = Completer<int>();
    final marker = '$_readyMarkerPrefix$readyToken';

    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (line) {
        final trimmed = line.trim();
        if (trimmed.startsWith(marker)) {
          _parseReadyLine(
            trimmed.substring(marker.length),
            portCompleter,
          );
        } else if (trimmed.isNotEmpty) {
          MiruLog.w('NodeBridge stdout: $trimmed');
        }
      },
      onError: (Object error) {
        if (!portCompleter.isCompleted) {
          portCompleter.completeError(error);
        }
      },
      onDone: () {
        if (!portCompleter.isCompleted) {
          portCompleter.completeError(
            NodeBridgeException(
              -32000,
              'Node bridge stdout closed before the ready handshake',
            ),
          );
        }
      },
    );

    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (line) {
        if (line.trim().isNotEmpty) {
          MiruLog.w('NodeBridge: $line');
        }
      },
      onError: (Object error) {
        MiruLog.w('NodeBridge stderr stream failed: $error');
      },
    );

    unawaited(process.exitCode.then(
      (code) {
        if (identical(_process, process)) {
          _markDead(code);
        }
      },
      onError: (Object error) {
        MiruLog.w('NodeBridge exit watcher failed: $error');
        if (identical(_process, process)) {
          _markDead(null);
        }
      },
    ));

    int port;
    try {
      port = await portCompleter.future.timeout(
        startupTimeout,
        onTimeout: () => throw NodeBridgeException(
          -32000,
          'Node bridge startup timed out after '
              '${startupTimeout.inMilliseconds}ms',
        ),
      );
    } catch (error) {
      MiruLog.w('NodeBridge: startup failed: $error');
      _safeKill(process);
      rethrow;
    }

    _process = process;
    _port = port;
    _token = token;
    _markedDead = false;
    _client = _createLoopbackClient();
    MiruLog.i(
      'NodeBridge: ready on 127.0.0.1:$port (node pid ${process.pid})',
    );
  }

  Future<dynamic> _callOnce(
    String method,
    Map<String, dynamic> params, {
    Duration? timeout,
  }) async {
    await ensureStarted();
    final port = _port;
    final token = _token;
    if (port == null || token == null) {
      throw NodeBridgeUnavailableException('Node bridge is not started');
    }
    return _sendJsonRpc(
      rpcUri: Uri.parse('http://127.0.0.1:$port/rpc'),
      token: token,
      method: method,
      params: params,
      timeout: timeout,
    );
  }

  Future<dynamic> _sendJsonRpc({
    required Uri rpcUri,
    required String? token,
    required String method,
    required Map<String, dynamic> params,
    Duration? timeout,
  }) async {
    final client = _client ??= _createLoopbackClient();
    final requestId = _nextRequestId++;
    final payload = jsonEncode(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': requestId,
      'method': method,
      'params': params,
    });

    final request = await client.postUrl(rpcUri);
    if (token != null && token.isNotEmpty) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $token',
      );
    }
    request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set('X-Miru-Bridge', '1');
    request.write(payload);

    final effectiveTimeout = timeout ?? _defaultCallTimeout;
    final response = await request.close().timeout(
      effectiveTimeout,
      onTimeout: () {
        request.abort();
        throw TimeoutException(
          'Node bridge call "$method" timed out',
          effectiveTimeout,
        );
      },
    );
    final body = await response.transform(utf8.decoder).join().timeout(
      effectiveTimeout,
    );

    if (response.statusCode == HttpStatus.unauthorized) {
      throw NodeBridgeException(
        -32000,
        'Node bridge rejected the request token',
      );
    }
    if (response.statusCode == HttpStatus.requestEntityTooLarge) {
      throw NodeBridgeException(-32600, 'Node bridge request body too large');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw NodeBridgeException(
        -32603,
        'Node bridge returned HTTP ${response.statusCode}',
        data: body,
      );
    }

    final Map<String, dynamic> decoded;
    try {
      final value = jsonDecode(body);
      if (value is! Map<String, dynamic>) {
        throw const FormatException('JSON-RPC response must be an object');
      }
      decoded = value;
    } catch (error) {
      throw NodeBridgeException(-32700, 'Invalid JSON-RPC response: $error');
    }

    final rawError = decoded['error'];
    if (rawError != null) {
      final errorMap = rawError is Map<String, dynamic>
          ? rawError
          : <String, dynamic>{};
      throw NodeBridgeException(
        (errorMap['code'] is num ? errorMap['code'] as num : -32000).toInt(),
        errorMap['message']?.toString() ?? 'Unknown bridge error',
        data: errorMap['data'],
        method: method,
      );
    }
    return decoded['result'];
  }

  Future<void> _restart() async {
    _markedDead = true;
    final process = _process;
    _process = null;
    _port = null;
    _token = null;
    _client?.close(force: true);
    _client = null;
    if (process != null) {
      _safeKill(process);
    }
    await ensureStarted();
  }

  Future<void> _waitForExit(Process process, Duration timeout) async {
    try {
      await process.exitCode.timeout(timeout);
    } on TimeoutException {
      MiruLog.w(
        'NodeBridge: sidecar did not exit after system.shutdown; killing',
      );
      _safeKill(process);
      try {
        await process.exitCode.timeout(const Duration(seconds: 2));
      } catch (error) {
        MiruLog.w('NodeBridge: forced kill did not reap the process: $error');
      }
    } catch (error) {
      MiruLog.w('NodeBridge: error while waiting for sidecar exit: $error');
    }
  }

  void _safeKill(Process? process) {
    if (process == null) {
      return;
    }
    if (Platform.isWindows) {
      try {
        final result = Process.runSync(
          'taskkill',
          ['/F', '/T', '/PID', '${process.pid}'],
        );
        if (result.exitCode != 0) {
          MiruLog.w(
            'NodeBridge: taskkill failed for pid ${process.pid}: '
            '${result.stderr}',
          );
        }
        return;
      } catch (_) {
        // Fall through to the plain kill below.
      }
    }
    try {
      process.kill();
    } catch (_) {
      // The process may have already exited on its own.
    }
  }

  void _reset() {
    _client?.close(force: true);
    _client = null;
    _process = null;
    _port = null;
    _token = null;
    _markedDead = false;
  }

  void _markDead(int? exitCode) {
    if (_markedDead) {
      return;
    }
    _markedDead = true;
    MiruLog.i('NodeBridge: sidecar exited with code $exitCode');
  }

  void _parseReadyLine(String payload, Completer<int> completer) {
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map) {
        final port = decoded['port'];
        if (port is int && port > 0) {
          if (!completer.isCompleted) {
            completer.complete(port);
          }
          return;
        }
      }
      if (!completer.isCompleted) {
        completer.completeError(
          NodeBridgeException(
            -32000,
            'Invalid bridge ready payload: $payload',
          ),
        );
      }
    } catch (error) {
      if (!completer.isCompleted) {
        completer.completeError(
          NodeBridgeException(
            -32000,
            'Failed to parse bridge ready payload: $error',
          ),
        );
      }
    }
  }

  String? _resolveNodeExecutable() {
    final override = Platform.environment['MIRU_NODE_BRIDGE_NODE'];
    if (override != null && override.trim().isNotEmpty) {
      final file = File(override.trim());
      if (file.existsSync()) {
        return file.absolute.path;
      }
      MiruLog.w(
        'NodeBridge: MIRU_NODE_BRIDGE_NODE points to a missing file: '
        '$override',
      );
    }

    final binaryName = Platform.isWindows ? 'node.exe' : 'node';
    final bridgeDir = _resolveBridgeDir();
    if (bridgeDir != null) {
      final runtimeDirs = Platform.isWindows
          ? const ['win-x64', 'win-arm64']
          : Platform.isAndroid
              ? const ['android-arm64', 'android-arm', 'android-x64']
              : Platform.isMacOS
                  ? const ['darwin-arm64', 'darwin-x64']
                  : const ['linux-x64', 'linux-arm64'];
      for (final rtDir in runtimeDirs) {
        final bundled = File(
          path.join(bridgeDir, 'runtime', rtDir, binaryName),
        );
        if (bundled.existsSync()) {
          return bundled.absolute.path;
        }
      }
    }

    final pathSep = Platform.isWindows ? ';' : ':';
    final pathEntries = (Platform.environment['PATH'] ?? '').split(pathSep);
    for (final entry in pathEntries) {
      if (entry.trim().isEmpty) {
        continue;
      }
      final candidate = File(path.join(entry.trim(), binaryName));
      if (candidate.existsSync()) {
        return candidate.absolute.path;
      }
    }

    if (!Platform.isWindows) {
      for (final posixCandidate in const [
        '/data/data/com.termux/files/usr/bin/node',
        '/usr/local/bin/node',
        '/opt/homebrew/bin/node',
        '/usr/bin/node',
      ]) {
        final f = File(posixCandidate);
        if (f.existsSync()) {
          return f.path;
        }
      }
    }

    try {
      final locator = Platform.isWindows ? 'where.exe' : 'which';
      final result = Process.runSync(locator, const ['node']);
      if (result.exitCode == 0) {
        final firstLine = result.stdout
            .toString()
            .trim()
            .split(RegExp(r'\r?\n'))
            .first
            .trim();
        if (firstLine.isNotEmpty && File(firstLine).existsSync()) {
          return File(firstLine).absolute.path;
        }
      }
    } catch (_) {
      // PATH scanning already covered the common case.
    }
    return null;
  }

  String? _resolveBridgeDir() {
    final override = Platform.environment['MIRU_NODE_BRIDGE_DIR'];
    if (override != null && override.trim().isNotEmpty) {
      final directory = Directory(override.trim());
      if (File(path.join(directory.path, 'index.js')).existsSync()) {
        return directory.absolute.path;
      }
      MiruLog.w(
        'NodeBridge: MIRU_NODE_BRIDGE_DIR does not contain index.js: '
        '$override',
      );
    }

    final candidates = <String>[
      path.join(File(Platform.resolvedExecutable).parent.path, 'node_bridge'),
      path.join(Directory.current.path, 'node_bridge'),
    ];
    try {
      final scriptPath = Platform.script.toFilePath();
      if (scriptPath.isNotEmpty && scriptPath != 'null') {
        candidates.add(path.join(path.dirname(scriptPath), 'node_bridge'));
      }
    } catch (_) {}
    for (final candidate in candidates) {
      try {
        if (File(path.join(candidate, 'index.js')).existsSync()) {
          return Directory(candidate).absolute.path;
        }
      } catch (_) {}
    }
    return null;
  }

  String? _resolveBridgeEntry() {
    final bridgeDir = _resolveBridgeDir();
    if (bridgeDir == null) {
      return null;
    }
    final indexPath = path.join(bridgeDir, 'index.js');
    return File(indexPath).existsSync() ? indexPath : null;
  }

  String _resolveWorkDir() {
    final override = Platform.environment['MIRU_NODE_BRIDGE_WORK_DIR'];
    if (override != null && override.trim().isNotEmpty) {
      return override.trim();
    }
    return Directory.systemTemp.path;
  }

  String _randomToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  HttpClient _createLoopbackClient() {
    final client = HttpOverrides.runWithHttpOverrides(
      () {
        final loopback = HttpClient();
        loopback.findProxy = (uri) => 'DIRECT';
        return loopback;
      },
      _directHttpOverrides,
    );
    client.connectionTimeout = const Duration(seconds: 15);
    return client;
  }
}

final HttpOverrides _directHttpOverrides = _DirectHttpOverrides();

/// Forces `HttpClient()` back to the native dart:io implementation inside its
/// zone, bypassing Miru's global `flutter_socks_proxy` override.
class _DirectHttpOverrides extends HttpOverrides {}
