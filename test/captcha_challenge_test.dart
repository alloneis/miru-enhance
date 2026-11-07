import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/utils/extension.dart';
import 'package:miru_app/utils/miru_directory.dart';
import 'package:miru_app/utils/request.dart';

const String projectScriptPath = 'example_scripts/demo_captcha_challenge.js';
const String deployedScriptPath =
    r'D:\Users\Administrator\Documents\miru\extensions\demo.captcha.challenge.js';

const String _extensionStub = r'''
class Extension {
  constructor() {
    this.lastRequestUrl = '';
    this.lastCaptchaUrl = '';
    this.lastCaptchaOptions = null;
    this.lastBrowserUrl = '';
    this.lastBrowserOptions = null;
    this.captchaSolveCount = 0;
    this.captchaSolved = false;
    this.requestHtml = '';
    this.challengeHtml = '';
    this.captchaResultCookies =
        'cf_clearance=demo-cleared-token; __cf_bm=demo-bm-token';
    this.captchaFinalUrl = '';
  }
  async load() {}
  async request(url, options) {
    this.lastRequestUrl = url;
    if (this.challengeHtml && !this.captchaSolved) {
      return this.challengeHtml;
    }
    if (url.indexOf('empty') >= 0) {
      return '';
    }
    return this.requestHtml;
  }
  async solveCaptcha(url, options) {
    const parsed =
      options && typeof options === 'string' ? JSON.parse(options) : (options || {});
    this.lastCaptchaUrl = url;
    this.lastCaptchaOptions = parsed;
    this.captchaSolveCount += 1;
    this.captchaSolved = true;
    return JSON.parse(JSON.stringify({
      success: true,
      cookies: this.captchaResultCookies,
      finalUrl: this.captchaFinalUrl || url,
    }));
  }
  async openBrowser(url, options) {
    this.lastBrowserUrl = url;
    this.lastBrowserOptions = options || {};
    return 'opened';
  }
  async browserRender(url, options) {
    return { success: true, html: '', cookies: '', currentUrl: url };
  }
}
''';

late Directory _testRoot;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _preloadQuickJsLibrary();

    _testRoot = Directory.systemTemp.createTempSync('miru_captcha_challenge_');
    final documentsDir =
        Directory('${_testRoot.path}/documents')..createSync(recursive: true);
    final cacheDir =
        Directory('${_testRoot.path}/cache')..createSync(recursive: true);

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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (_testRoot.existsSync()) {
      try {
        _testRoot.deleteSync(recursive: true);
      } catch (_) {
        // Best effort cleanup of the temporary cookie fixture directory.
      }
    }
  });

  test('Captcha demo extension script metadata parses correctly', () {
    final script = File(projectScriptPath).readAsStringSync();
    final ext = ExtensionUtils.parseExtension(script);

    expect(ext.name, 'Captcha & Human Verification Demo (人机验证交互演示)');
    expect(ext.version, 'v0.1.0');
    expect(ext.author, 'MiruDev');
    expect(ext.lang, 'all');
    expect(ext.license, 'MIT');
    expect(ext.icon, 'https://www.cloudflare.com/favicon.ico');
    expect(ext.package, 'demo.captcha.challenge');
    expect(ext.type, ExtensionType.fikushon);
    expect(ext.webSite, 'https://nowsecure.nl');
    expect(ext.description, isNotNull);
    expect(ext.description, isNotEmpty);
    expect(ext.description, contains('Cloudflare/WAF'));
    expect(ext.description, contains('Cookie'));
  });

  test('deployed Captcha extension copy is up to date and identical', () {
    final source = File(projectScriptPath).readAsStringSync();
    final deployed = File(deployedScriptPath);

    expect(
      deployed.existsSync(),
      isTrue,
      reason: 'Missing deployed copy: $deployedScriptPath',
    );
    expect(deployed.readAsStringSync(), source);
  });

  test(
    'solveCaptcha bridge stub forwards arguments, parses options, '
    'and returns the verified result structure',
    () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      runtime.evaluate('''
        var captchaBridgeResult = null;
        var captchaBridgeError = null;
        var captchaInstance = new DemoCaptchaChallenge();
        captchaInstance.solveCaptcha(
          'https://nowsecure.nl/?challenge=turnstile',
          {
            title: '请在弹出的窗口中完成人机验证',
            finishUrlKeyword: '',
            baseSite: 'https://nowsecure.nl',
          }
        ).then(function (r) {
          captchaBridgeResult = JSON.stringify(r);
        }).catch(function (e) {
          captchaBridgeError = String(e);
        });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'captchaBridgeResult',
        errorVar: 'captchaBridgeError',
      );
      final result = jsonDecode(resultJson as String) as Map<String, dynamic>;

      // Returned result structure matches the jsSolveCaptcha bridge contract.
      expect(result['success'], isTrue);
      expect(
        result['cookies'],
        'cf_clearance=demo-cleared-token; __cf_bm=demo-bm-token',
      );
      expect(
        result['finalUrl'],
        'https://nowsecure.nl/?challenge=turnstile',
      );

      // Argument passing: the challenge URL reached the bridge unchanged.
      expect(
        runtime.evaluate('captchaInstance.lastCaptchaUrl').rawResult,
        'https://nowsecure.nl/?challenge=turnstile',
      );

      // Options parsing survived the JSON bridge round trip.
      final optionsJson = runtime
          .evaluate('JSON.stringify(captchaInstance.lastCaptchaOptions)')
          .rawResult as String;
      final options = jsonDecode(optionsJson) as Map<String, dynamic>;
      expect(options['title'], '请在弹出的窗口中完成人机验证');
      expect(options['finishUrlKeyword'], '');
      expect(options['baseSite'], 'https://nowsecure.nl');
    },
  );

  test(
    'verification cookies are stored in MiruRequest and reused by later '
    'requests',
    () async {
      const challengeUrl = 'https://nowsecure.nl/?challenge=slider';
      const baseUrl = 'https://nowsecure.nl/';
      const verifiedCookies =
          'cf_clearance=abc123def; __cf_bm=ghi456jkl; '
          'expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly';

      await MiruRequest.cleanCookie(challengeUrl);
      await MiruRequest.cleanCookie(baseUrl);

      // Simulate the client verification completing and syncing cookies.
      await MiruRequest.setCookie(verifiedCookies, challengeUrl);
      final captured = await MiruRequest.getCookie(challengeUrl);
      expect(captured, contains('cf_clearance=abc123def'));
      expect(captured, contains('__cf_bm=ghi456jkl'));
      // Set-Cookie attributes must not be persisted as standalone cookies.
      expect(captured, isNot(contains('expires=')));
      expect(captured, isNot(contains('Max-Age=')));
      expect(captured, isNot(contains('Secure=')));

      // Miru persists verified cookies against the base site so every page
      // under nowsecure.nl shares them.
      await MiruRequest.setCookie(captured, baseUrl);
      final shared = await MiruRequest.getCookie(baseUrl);
      expect(shared, contains('cf_clearance=abc123def'));
      expect(shared, contains('__cf_bm=ghi456jkl'));

      // A subsequent request to another page on the same domain reuses them.
      final afterVerification =
          await MiruRequest.getCookie('https://nowsecure.nl/protected');
      expect(afterVerification, contains('cf_clearance=abc123def'));
      expect(afterVerification, contains('__cf_bm=ghi456jkl'));

      // The cookies were persisted to the on-disk jar, not just held in
      // memory.
      final cookieRoot = Directory('${MiruDirectory.getDirectory}/.cookies');
      expect(cookieRoot.existsSync(), isTrue);
      final persistedFiles = cookieRoot
          .listSync(recursive: true)
          .whereType<File>()
          .toList();
      expect(persistedFiles, isNotEmpty);
    },
  );

  test(
    'watch delegates to solveCaptcha and returns a valid non-null title '
    'and content structure',
    () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      const challengeHtml = '''
<html>
  <head><title>Just a moment...</title></head>
  <body>
    <div id="challenge-running">
      Checking your browser before accessing nowsecure.nl
    </div>
    <div class="cf-browser-verification">Verify you are human to continue</div>
  </body>
</html>
''';

      const finalHtml = '''
<html>
  <head><title>人机验证挑战演示 - 验证成功</title></head>
  <body>
    <h1>人机验证挑战演示</h1>
    <div class="content">
      <p>这是验证通过后抓取到的第一段正文。</p>
      <p>第二段介绍 Cloudflare / WAF 人机验证的客户端委托流程。</p>
      <p></p>
    </div>
  </body>
</html>
''';

      runtime.evaluate('''
        var captchaWatchResult = null;
        var captchaWatchError = null;
        var captchaInstance = new DemoCaptchaChallenge();
        captchaInstance.challengeHtml = ${jsonEncode(challengeHtml)};
        captchaInstance.requestHtml = ${jsonEncode(finalHtml)};
        captchaInstance.watch('https://nowsecure.nl/#solve_captcha')
          .then(function (r) {
            captchaWatchResult = JSON.stringify(r);
          })
          .catch(function (e) {
            captchaWatchError = String(e);
          });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'captchaWatchResult',
        errorVar: 'captchaWatchError',
      );
      final result = jsonDecode(resultJson as String) as Map<String, dynamic>;

      expect(result['title'], isNotNull);
      expect(result['title'], isNotEmpty);
      expect(result['title'], contains('验证成功'));
      expect(result['url'], 'https://nowsecure.nl/');
      expect(result['type'], 'fikushon');
      expect(result['content'], isA<List<dynamic>>());

      final content = (result['content'] as List).cast<String>();
      expect(content, isNotEmpty);
      expect(content.join('\n'), contains('客户端交互验证完成'));
      expect(content.join('\n'), contains('cf_clearance=demo-cleared-token'));
      expect(content.join('\n'), contains('第一段正文'));
      expect(content.join('\n'), contains('第二段介绍'));

      // The solve episode delegated to the client with the marker stripped
      // from the challenge URL.
      expect(
        runtime.evaluate('captchaInstance.lastCaptchaUrl').rawResult,
        'https://nowsecure.nl/',
      );
      final optionsJson = runtime
          .evaluate('JSON.stringify(captchaInstance.lastCaptchaOptions)')
          .rawResult as String;
      final options = jsonDecode(optionsJson) as Map<String, dynamic>;
      expect(options['title'], '请在弹出的窗口中完成人机验证');
      expect(options['finishUrlKeyword'], '');
      expect(runtime.evaluate('captchaInstance.captchaSolveCount').rawResult, 1);

      // Without the solve marker, a challenged URL or challenge page is still
      // detected automatically and delegated to the client.
      runtime.evaluate('''
        captchaWatchResult = null;
        captchaWatchError = null;
        captchaInstance.captchaSolved = false;
        captchaInstance.captchaSolveCount = 0;
        captchaInstance.watch('https://nowsecure.nl/?challenge=turnstile')
          .then(function (r) {
            captchaWatchResult = JSON.stringify(r);
          })
          .catch(function (e) {
            captchaWatchError = String(e);
          });
      ''');

      final autoJson = await _awaitJsResult(
        runtime,
        resultVar: 'captchaWatchResult',
        errorVar: 'captchaWatchError',
      );
      final auto = jsonDecode(autoJson as String) as Map<String, dynamic>;

      expect(auto['title'], isNotNull);
      expect(auto['title'], isNotEmpty);
      expect(auto['content'], isA<List<dynamic>>());
      expect((auto['content'] as List).cast<String>(), isNotEmpty);
      expect(runtime.evaluate('captchaInstance.captchaSolveCount').rawResult, 1);
      expect(
        runtime.evaluate('captchaInstance.lastCaptchaUrl').rawResult,
        'https://nowsecure.nl/?challenge=turnstile',
      );
    },
  );
}

QuickJsRuntime2 _createRuntime(String script) {
  final runtime = QuickJsRuntime2();
  runtime.evaluate(_extensionStub);
  runtime.evaluate(_transformScript(script));
  return runtime;
}

String _transformScript(String script) {
  final pattern = RegExp(
    r'export\s+default\s+class(?:\s+\w+)?\s+extends\s+Extension',
  );
  if (!pattern.hasMatch(script)) {
    throw StateError('Extension class declaration not found in script');
  }
  return script.replaceFirst(pattern, 'class DemoCaptchaChallenge extends Extension');
}

Future<dynamic> _awaitJsResult(
  QuickJsRuntime2 runtime, {
  required String resultVar,
  required String errorVar,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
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
