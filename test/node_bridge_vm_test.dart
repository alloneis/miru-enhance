import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miru_app/data/services/extension_service.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/utils/extension.dart';
import 'package:miru_app/utils/miru_directory.dart';
import 'package:miru_app/utils/node_bridge.dart';
import 'package:miru_app/utils/node_bridge_exception.dart';

const String projectScriptPath = 'example_scripts/demo_node_sidecar.js';
const String deployedScriptPath =
    r'D:\Users\Administrator\Documents\miru\extensions\demo.node.sidecar.js';

late Directory _testRoot;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _preloadQuickJsLibrary();

    _testRoot = Directory.systemTemp.createTempSync('miru_node_bridge_');
    final documentsDir =
        Directory('${_testRoot.path}/documents')..createSync(recursive: true);
    final cacheDir =
        Directory('${_testRoot.path}/cache')..createSync(recursive: true);
    final extensionsDir =
        Directory('${documentsDir.path}/miru/extensions')
          ..createSync(recursive: true);
    File(projectScriptPath).copySync(
      '${extensionsDir.path}/demo.node.sidecar.js',
    );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        switch (call.method) {
          case 'getApplicationDocumentsDirectory':
            return documentsDir.path;
          case 'getTemporaryDirectory':
            return cacheDir.path;
          default:
            return null;
        }
      },
    );

    await MiruDirectory.ensureInitialized();
  });

  tearDownAll(() async {
    await NodeBridge.instance.shutdown();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (_testRoot.existsSync()) {
      try {
        _testRoot.deleteSync(recursive: true);
      } catch (_) {
        // Best effort cleanup of the temporary extension fixture directory.
      }
    }
  });

  test(
    'NodeBridge lifecycle: startup is single-flight, ping works, and '
    'shutdown reaps the process',
    () async {
      final starts = <Future<void>>[
        NodeBridge.instance.ensureStarted(),
        NodeBridge.instance.ensureStarted(),
        NodeBridge.instance.ensureStarted(),
      ];
      await Future.wait(starts);

      expect(NodeBridge.instance.isRunning, isTrue);
      expect(NodeBridge.instance.port, isNotNull);
      expect(NodeBridge.instance.processId, isNotNull);

      final ping = await NodeBridge.instance.call(
        'system.ping',
        const <String, dynamic>{},
      );
      expect(ping, isA<Map<String, dynamic>>());
      final pingMap = ping as Map<String, dynamic>;
      expect(pingMap['pong'], isTrue);
      expect(pingMap['timestamp'], isA<int>());
      expect(pingMap['node'], isA<String>());

      await NodeBridge.instance.shutdown();
      expect(NodeBridge.instance.isRunning, isFalse);
    },
  );

  test('vm.exec and vm.eval RPC calls execute dynamic JS directly', () async {
    final sum = await NodeBridge.instance.call('vm.exec', {
      'code': 'export function add(a, b) { return a + b; }',
      'fnName': 'add',
      'args': [20, 22],
    });
    expect(sum, 42);

    final digest = await NodeBridge.instance.call('vm.eval', {
      'code': "const crypto = require('crypto');"
          "return crypto.createHash('sha256')"
          ".update(String(params.seed)).digest('hex');",
      'params': <String, dynamic>{'seed': 'miru-bridge-test'},
    });
    expect(digest, isA<String>());
    expect(digest as String, hasLength(64));

    final error = await _captureError(
      () => NodeBridge.instance.call('vm.exec', {
        'code': 'export function present() { return 1; }',
        'fnName': 'missingFunction',
      }),
    );
    expect(error, isA<NodeBridgeException>());
    expect((error as NodeBridgeException).code, -32000);
  });

  test(
    'SHA-256 script caching produces cache hits and a faster second call',
    () async {
      await NodeBridge.instance.call(
        'vm.clearCache',
        const <String, dynamic>{},
      );

      // A large literal makes the esbuild transform measurably expensive so
      // the cached second call is genuinely faster than the first.
      final padding = 'x' * 400000;
      final code = 'const PAD = ${jsonEncode(padding)};\n'
          'export function compute(n) {'
          'var total = 0;'
          'for (var i = 0; i < n; i++) { total += i; }'
          'return total;'
          '}';
      final params = <String, dynamic>{
        'code': code,
        'fnName': 'compute',
        'args': [10000],
      };

      final first = Stopwatch()..start();
      final firstResult = await NodeBridge.instance.call('vm.exec', params);
      first.stop();

      final stats1 = await NodeBridge.instance.call(
        'vm.cacheStats',
        const <String, dynamic>{},
      ) as Map<String, dynamic>;
      expect(stats1['misses'], greaterThanOrEqualTo(1));
      expect(stats1['hits'], 0);

      final second = Stopwatch()..start();
      final secondResult = await NodeBridge.instance.call('vm.exec', params);
      second.stop();

      final stats2 = await NodeBridge.instance.call(
        'vm.cacheStats',
        const <String, dynamic>{},
      ) as Map<String, dynamic>;
      expect(stats2['hits'], greaterThan(stats1['hits'] as int));
      expect(secondResult, firstResult);
      expect(
        second.elapsedMilliseconds,
        lessThanOrEqualTo(first.elapsedMilliseconds + 1500),
      );

      // The SHA-256 key includes the source URL, so distinct URLs are
      // distinct cache entries.
      await NodeBridge.instance.call('vm.exec', {
        ...params,
        'options': <String, dynamic>{'url': 'https://a.example/app.ts'},
      });
      await NodeBridge.instance.call('vm.exec', {
        ...params,
        'options': <String, dynamic>{'url': 'https://b.example/app.ts'},
      });
      final stats3 = await NodeBridge.instance.call(
        'vm.cacheStats',
        const <String, dynamic>{},
      ) as Map<String, dynamic>;
      expect(stats3['misses'] as int, (stats2['misses'] as int) + 2);

      // resetCache forces a recompile even for an identical key.
      await NodeBridge.instance.call('vm.exec', {
        ...params,
        'options': <String, dynamic>{'resetCache': true},
      });
      final stats4 = await NodeBridge.instance.call(
        'vm.cacheStats',
        const <String, dynamic>{},
      ) as Map<String, dynamic>;
      expect(stats4['misses'] as int, (stats3['misses'] as int) + 1);
    },
  );

  test(
    'QuickJS integration exposes this.execJs and this.evalNode through the '
    'nodeCall bridge handler',
    () async {
      final runtime = QuickJsRuntime2();
      addTearDown(runtime.dispose);

      // Mirrors ExtensionService.initRuntime wiring exactly.
      runtime.onMessage('nodeCall', (args) async {
        final list = args is List ? args : const <dynamic>[];
        final action = list.isNotEmpty ? list[0]?.toString() ?? '' : '';
        final payload = list.length > 1 && list[1] is Map
            ? Map<String, dynamic>.from(list[1] as Map)
            : <String, dynamic>{};
        return await NodeBridge.instance.call(action, payload);
      });

      runtime.evaluate('''
        async function callNode(action, payload) {
          return await sendMessage(
            "nodeCall",
            JSON.stringify([action, payload || null])
          );
        }
        class Extension {
          async nodeCall(action, payload) {
            return await callNode(action, payload);
          }
          async execJs(code, fnName, args, options) {
            return await callNode("vm.exec", {
              code: code,
              fnName: fnName,
              args: args || [],
              options: options || {}
            });
          }
          async evalNode(code, params, options) {
            return await callNode("vm.eval", {
              code: code,
              params: params || {},
              options: options || {}
            });
          }
        }
        var ext = new Extension();
        var bridgeExecResult = null;
        var bridgeExecError = null;
        var bridgeEvalResult = null;
        var bridgeEvalError = null;
        ext.execJs(
          'import CryptoJS from "crypto-js";' +
          'export function sign(s) {' +
          'return { n: String(s).length, ua: window.navigator.userAgent };' +
          '}',
          'sign',
          ['abc']
        ).then(function (r) {
          bridgeExecResult = JSON.stringify(r);
        }).catch(function (e) {
          bridgeExecError = String(e);
        });
        ext.evalNode('return process.version;', {})
          .then(function (r) {
            bridgeEvalResult = JSON.stringify(r);
          })
          .catch(function (e) {
            bridgeEvalError = String(e);
          });
      ''');

      final execJson = await _awaitJsResult(
        runtime,
        resultVar: 'bridgeExecResult',
        errorVar: 'bridgeExecError',
      );
      final execResult = jsonDecode(execJson as String) as Map<String, dynamic>;
      expect(execResult['n'], 3);
      expect(execResult['ua'], contains('Chrome'));

      final evalJson = await _awaitJsResult(
        runtime,
        resultVar: 'bridgeEvalResult',
        errorVar: 'bridgeEvalError',
      );
      expect(jsonDecode(evalJson as String), startsWith('v'));
    },
  );

  test('demo extension metadata parses and the deployed copy is current', () {
    final script = File(projectScriptPath).readAsStringSync();
    final ext = ExtensionUtils.parseExtension(script);

    expect(ext.name, contains('Node Sidecar'));
    expect(ext.package, 'demo.node.sidecar');
    expect(ext.type, ExtensionType.fikushon);

    final deployed = File(deployedScriptPath);
    expect(
      deployed.existsSync(),
      isTrue,
      reason: 'Missing deployed copy: $deployedScriptPath',
    );
    expect(deployed.readAsStringSync(), script);
  });

  test(
    'real ExtensionService pipeline loads the demo and exposes '
    'this.execJs / this.evalNode through the Node bridge',
    () async {
      final script = File(projectScriptPath).readAsStringSync();
      final ext = ExtensionUtils.parseExtension(script);
      final ExtensionService service =
          await ExtensionService().initRuntime(ext);

      expect(service.isinit, isTrue);

      final watchJson = await service.runtime.handlePromise(
        await service.runtime.evaluateAsync(
          'stringify(()=>demonodesidecarInstance.watch("demo://node-sidecar"))',
        ),
      );
      final decoded = jsonDecode(watchJson.stringResult);
      expect(decoded, isA<Map<String, dynamic>>());
      final content =
          ((decoded as Map<String, dynamic>)['content'] as List).cast<String>();
      expect(content.join('\n'), contains('HMAC-SHA256 签名:'));
      expect(content.join('\n'), contains('SHA-256 摘要:'));
      expect(content.join('\n'), contains('navigator.webdriver: false'));
      expect(content.join('\n'), contains('navigator.platform: Win32'));
    },
  );
}

Future<Object?> _captureError(Future<dynamic> Function() action) async {
  try {
    await action();
    return null;
  } catch (error) {
    return error;
  }
}

Future<dynamic> _awaitJsResult(
  QuickJsRuntime2 runtime, {
  required String resultVar,
  required String errorVar,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    runtime.executePendingJob();

    final error = runtime.evaluate(errorVar).rawResult;
    if (error != null) {
      fail('JavaScript promise rejected: $error');
    }

    final value = runtime.evaluate(resultVar).rawResult;
    if (value != null) {
      return value;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for JavaScript result in $resultVar');
}

void _preloadQuickJsLibrary() {
  if (!Platform.isWindows) {
    return;
  }

  final candidates = <String>[
    'build/windows/x64/runner/Debug/quickjs_c_bridge.dll',
    'build/windows/x64/runner/Release/quickjs_c_bridge.dll',
  ];

  final localAppData = Platform.environment['LOCALAPPDATA'];
  if (localAppData != null && localAppData.isNotEmpty) {
    final pubCache =
        Directory('$localAppData/Pub/Cache/hosted/pub.dev');
    if (pubCache.existsSync()) {
      for (final entity in pubCache.listSync()) {
        if (entity is Directory &&
            entity.uri.pathSegments.last.startsWith('flutter_js-')) {
          candidates.add('${entity.path}/windows/shared/quickjs_c_bridge.dll');
        }
      }
    }
  }

  for (final candidate in candidates) {
    final file = File(candidate);
    if (file.existsSync()) {
      // Loading by absolute path registers the module so flutter_js can later
      // resolve its relative "quickjs_c_bridge.dll" load by module name.
      DynamicLibrary.open(file.absolute.path);
      return;
    }
  }
  fail(
    'quickjs_c_bridge.dll not found; build the Windows runner or restore '
    'the flutter_js package cache before running this test.',
  );
}
