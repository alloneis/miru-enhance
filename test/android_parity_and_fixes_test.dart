import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/services.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:miru_app/data/services/npm_bundler.dart';
import 'package:miru_app/data/services/npm_registry_installer.dart';
import 'package:miru_app/utils/miru_directory.dart';
import 'package:miru_app/utils/mobile_js_bridge_fallback.dart';
import 'package:miru_app/utils/request.dart';
import 'package:miru_app/views/widgets/platform_widget.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory tempRoot;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _preloadQuickJsLibrary();

    tempRoot = Directory.systemTemp.createTempSync('miru_android_parity_');
    final docs = Directory(path.join(tempRoot.path, 'docs'))
      ..createSync(recursive: true);
    final cache = Directory(path.join(tempRoot.path, 'cache'))
      ..createSync(recursive: true);
    final support = Directory(path.join(tempRoot.path, 'support'))
      ..createSync(recursive: true);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        switch (call.method) {
          case 'getApplicationDocumentsDirectory':
            return docs.path;
          case 'getTemporaryDirectory':
            return cache.path;
          case 'getApplicationSupportDirectory':
            return support.path;
          default:
            return null;
        }
      },
    );

    await MiruDirectory.ensureInitialized();
  });

  tearDownAll(() {
    MobileJsBridgeFallback.instance.clearCache();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (tempRoot.existsSync()) {
      try {
        tempRoot.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets(
    'PlatformBuildWidget outside Obx updates reactively without GetX improper use exception',
    (WidgetTester tester) async {
      final sourceUrl = 'https://cdn.example.com/1.m3u8'.obs;
      final headers = <String, String>{'Referer': 'https://ikanbot.com/'}.obs;

      await tester.pumpWidget(
        fluent.FluentApp(
          home: PlatformBuildWidget(
            androidBuilder: (context) => Obx(
              () => fluent.Text('${sourceUrl.value}|${headers['Referer']}'),
            ),
            desktopBuilder: (context) => Obx(
              () => fluent.Text('${sourceUrl.value}|${headers['Referer']}'),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(
        find.text('https://cdn.example.com/1.m3u8|https://ikanbot.com/'),
        findsOneWidget,
      );

      sourceUrl.value = 'https://cdn.example.com/2.m3u8';
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(
        find.text('https://cdn.example.com/2.m3u8|https://ikanbot.com/'),
        findsOneWidget,
      );
    },
  );

  test(
    'MiruRequest.ensureInitialized is idempotent and does not throw LateInitializationError',
    () async {
      await MiruRequest.ensureInitialized();
      await MiruRequest.ensureInitialized();
      expect(MiruRequest.isInitialized, isTrue);
    },
  );

  test(
    'MobileJsBridgeFallback executes ESM, CommonJS, Node crypto/Buffer shims, and caches VM contexts',
    () async {
      MobileJsBridgeFallback.instance.clearCache();

      final ping = await MobileJsBridgeFallback.instance.dispatch(
        'system.ping',
        const <String, dynamic>{},
      ) as Map<String, dynamic>;
      expect(ping['pong'], isTrue);
      expect(ping['mode'], 'mobile-builtin');

      const code = r'''
        const crypto = require('crypto');

        export function signPayload(secret, text) {
          const md5Hex = crypto.createHash('md5').update(text).digest('hex');
          const hmacHex = crypto.createHmac('sha256', secret).update(md5Hex).digest('hex');
          const b64 = Buffer.from(text, 'utf8').toString('base64');
          const domVal = document.getElementById('current_id')?.value || '';
          return { md5Hex, hmacHex, b64, domVal };
        }
      ''';

      final first = await MobileJsBridgeFallback.instance.execJs({
        'code': code,
        'fnName': 'signPayload',
        'args': ['key123', 'miru-android'],
        'options': {
          'url': 'https://www.ikanbot.com/play/384888',
          'html': '<input type="hidden" id="current_id" value="384888"/>',
        },
      }) as Map<String, dynamic>;

      expect(first['b64'], base64Encode(utf8.encode('miru-android')));
      expect(first['domVal'], '384888');
      expect((first['md5Hex'] as String).length, 32);
      expect((first['hmacHex'] as String).length, 64);

      // Second call with identical code+url hits the compiled context cache.
      final second = await MobileJsBridgeFallback.instance.execJs({
        'code': code,
        'fnName': 'signPayload',
        'args': ['key123', 'miru-android'],
        'options': {
          'url': 'https://www.ikanbot.com/play/384888',
        },
      }) as Map<String, dynamic>;
      expect(second['md5Hex'], first['md5Hex']);

      final stats = MobileJsBridgeFallback.instance.getCacheStats();
      expect(stats['hits'], greaterThanOrEqualTo(1));

      final evalRes = await MobileJsBridgeFallback.instance.evalNode({
        'code': 'return params.a + params.b;',
        'params': {'a': 19, 'b': 23},
      });
      expect(evalRes, 42);
    },
  );

  test(
    'NpmRegistryInstaller tar extractor and NpmBundler package alias require() work end-to-end',
    () async {
      final npmDir = Directory(path.join(tempRoot.path, 'npm_ws'))
        ..createSync(recursive: true);
      File(path.join(npmDir.path, 'package.json')).writeAsStringSync(
        jsonEncode({
          'name': 'miru-js-env',
          'version': '1.0.0',
          'main': 'index.js',
          'dependencies': {'demo-adder': '^1.0.0'},
        }),
      );
      File(path.join(npmDir.path, 'index.js')).writeAsStringSync(
        '// workspace entry\n',
      );

      final tarArchive = _buildSimpleTar({
        'package/package.json': jsonEncode({
          'name': 'demo-adder',
          'version': '1.0.0',
          'main': 'lib/main.js',
        }),
        'package/lib/main.js':
            'module.exports = { add: function(x, y) { return x + y; } };',
      });

      final pkgTarget =
          Directory(path.join(npmDir.path, 'node_modules', 'demo-adder'))
            ..createSync(recursive: true);
      await NpmRegistryInstaller.extractTarToDirectory(tarArchive, pkgTarget);

      expect(
        File(path.join(pkgTarget.path, 'lib', 'main.js')).existsSync(),
        isTrue,
      );

      final bundleOut = File(path.join(tempRoot.path, '05_npm_bundle.js'));
      NpmBundler.buildBundle(npmDir, bundleOut);
      expect(bundleOut.existsSync(), isTrue);

      final rt = QuickJsRuntime2();
      addTearDown(rt.dispose);
      rt.evaluate(bundleOut.readAsStringSync());
      final sum = rt.evaluate("require('demo-adder').add(17, 25)").rawResult;
      expect(sum, 42);
    },
  );
}

Uint8List _buildSimpleTar(Map<String, String> files) {
  final builder = BytesBuilder();
  for (final entry in files.entries) {
    final contentBytes = utf8.encode(entry.value);
    final header = Uint8List(512);

    final nameBytes = utf8.encode(entry.key);
    header.setRange(0, nameBytes.length, nameBytes);

    void writeAscii(int offset, String text) {
      final b = ascii.encode(text);
      header.setRange(offset, offset + b.length, b);
    }

    writeAscii(100, '0000644\x00');
    writeAscii(108, '0000000\x00');
    writeAscii(116, '0000000\x00');
    final sizeOctal = contentBytes.length.toRadixString(8).padLeft(11, '0');
    writeAscii(124, '$sizeOctal\x00');
    writeAscii(136, '00000000000\x00');
    // Checksum placeholder (8 spaces)
    writeAscii(148, '        ');
    header[156] = 48; // '0' regular file
    writeAscii(257, 'ustar\x00');
    writeAscii(263, '00');

    var checksum = 0;
    for (final byte in header) {
      checksum += byte;
    }
    final chkOctal = checksum.toRadixString(8).padLeft(6, '0');
    writeAscii(148, '$chkOctal\x00 ');

    builder.add(header);
    builder.add(contentBytes);
    final remainder = contentBytes.length % 512;
    if (remainder != 0) {
      builder.add(Uint8List(512 - remainder));
    }
  }
  // End-of-archive markers (two 512-byte zero blocks)
  builder.add(Uint8List(1024));
  return builder.toBytes();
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
    final pubCache = Directory('$localAppData/Pub/Cache/hosted/pub.dev');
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
      DynamicLibrary.open(file.absolute.path);
      return;
    }
  }
}
