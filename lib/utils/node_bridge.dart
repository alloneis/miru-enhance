import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/node_bridge_exception.dart';
import 'package:path/path.dart' as path;

/// Manages the Windows-only Node.js sidecar that powers `vm.exec`, `vm.eval`,
/// `tlsFetch`, and `browser.render` for QuickJS extensions.
///
/// The bridge is opt-in and lazy: nothing is spawned until an extension calls
/// `Extension.nodeCall(...)`. The loopback RPC client is deliberately isolated
/// from Miru's global `flutter_socks_proxy` `HttpOverrides` so bridge traffic
/// is never routed through the app proxy.
class NodeBridge {
  NodeBridge._();

  static final NodeBridge instance = NodeBridge._();

  static const Duration _defaultStartupTimeout = Duration(seconds: 15);
  static const Duration _defaultCallTimeout = Duration(seconds: 30);
  static const String _readyMarkerPrefix = 'MIRU_BRIDGE_READY_';

  Process? _process;
  HttpClient? _client;
  int? _port;
  String? _token;
  Future<void>? _startFuture;
  int _nextRequestId = 1;
  bool _markedDead = false;
  bool _shuttingDown = false;

  /// Whether the sidecar finished its startup handshake and is still alive.
  bool get isRunning =>
      _process != null && _port != null && _token != null && !_markedDead;

  /// The loopback port the bridge is listening on, once started.
  int? get port => _port;

  /// The pid of the managed `node.exe` process, once started.
  int? get processId => _process?.pid;

  /// Starts the sidecar exactly once. Concurrent callers share the same
  /// startup attempt and never spawn duplicate processes.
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

  /// Sends one JSON-RPC 2.0 request over the authenticated loopback channel
  /// and returns its `result`. A JSON-RPC `error` becomes a
  /// [NodeBridgeException]; a dead sidecar is restarted and retried once.
  Future<dynamic> call(
    String method,
    Map<String, dynamic> params, {
    Duration? timeout,
  }) async {
    try {
      return await _callOnce(method, params, timeout: timeout);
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
        'NodeBridge: node.exe not found. Set MIRU_NODE_BRIDGE_NODE, '
        'bundle node_bridge/runtime/win-x64/node.exe, or add Node.js to PATH.',
      );
      throw NodeBridgeUnavailableException(
        'node.exe was not found; the Node sidecar cannot start',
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
      MiruLog.w('NodeBridge: failed to launch node.exe: $error');
      throw NodeBridgeUnavailableException(
        'Failed to launch node.exe: $error',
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
          // Stdout is reserved for the handshake; anything else is unexpected
          // and is surfaced without breaking the scan for the marker.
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
    final client = _client;
    final port = _port;
    final token = _token;
    if (client == null || port == null || token == null) {
      throw NodeBridgeUnavailableException('Node bridge is not started');
    }

    final requestId = _nextRequestId++;
    final payload = jsonEncode(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': requestId,
      'method': method,
      'params': params,
    });

    final request = await client.postUrl(
      Uri.parse('http://127.0.0.1:$port/rpc'),
    );
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer $token',
    );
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
      // `Process.kill()` only terminates the direct child (node.exe). Chrome
      // processes spawned by puppeteer-real-browser live in the same tree, so
      // force-kill the whole tree to avoid orphaned chrome.exe zombies.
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

    final bridgeDir = _resolveBridgeDir();
    if (bridgeDir != null) {
      final bundled = File(
        path.join(bridgeDir, 'runtime', 'win-x64', 'node.exe'),
      );
      if (bundled.existsSync()) {
        return bundled.absolute.path;
      }
    }

    final pathEntries = (Platform.environment['PATH'] ?? '').split(';');
    for (final entry in pathEntries) {
      if (entry.trim().isEmpty) {
        continue;
      }
      final candidate = File(path.join(entry.trim(), 'node.exe'));
      if (candidate.existsSync()) {
        return candidate.absolute.path;
      }
    }

    try {
      final result = Process.runSync('where.exe', const ['node']);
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
      // where.exe unavailable; PATH scanning already covered the common case.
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
      // Release layout: node_bridge sits next to miru.exe.
      path.join(File(Platform.resolvedExecutable).parent.path, 'node_bridge'),
      // Debug/test layout: node_bridge sits next to the working directory.
      path.join(Directory.current.path, 'node_bridge'),
    ];
    final scriptPath = Platform.script.toFilePath();
    if (scriptPath.isNotEmpty && scriptPath != 'null') {
      candidates.add(path.join(path.dirname(scriptPath), 'node_bridge'));
    }
    for (final candidate in candidates) {
      if (File(path.join(candidate, 'index.js')).existsSync()) {
        return Directory(candidate).absolute.path;
      }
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
/// zone, bypassing Miru's global `flutter_socks_proxy` override. The client is
/// then pinned to `DIRECT` so loopback traffic can never hit the SOCKS proxy.
class _DirectHttpOverrides extends HttpOverrides {
  // The inherited createHttpClient() returns the native dart:io client, which
  // is exactly what we want: this zone override exists only to shadow Miru's
  // global flutter_socks_proxy HttpOverrides.
}
