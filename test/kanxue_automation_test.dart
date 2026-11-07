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

const String projectScriptPath = 'example_scripts/demo_kanxue_login.js';
const String deployedScriptPath =
    r'D:\Users\Administrator\Documents\miru\extensions\demo.kanxue.login.js';

const String _extensionStub = r'''
class Extension {
  constructor() {
    this.lastRequestUrl = '';
    this.lastLoginUrl = '';
    this.lastBrowserUrl = '';
    this.lastBrowserOptions = null;
    this.registeredKey = '';
    this.registeredValue = '';
    this.requestHtml = '';
    this.flag = '';
  }
  async load() {}
  async getSetting(key) { return this.flag; }
  async registerSetting(settings) {
    this.registeredKey = settings.key;
    this.registeredValue = settings.value;
    return true;
  }
  async openLogin(url) {
    this.lastLoginUrl = url;
    return 'token=abc123; sessionid=xyz789';
  }
  async openBrowser(url, options) {
    this.lastBrowserUrl = url;
    this.lastBrowserOptions = options || {};
    return 'opened';
  }
  async request(url, options) {
    this.lastRequestUrl = url;
    if (url.indexOf('empty') >= 0) { return ''; }
    return this.requestHtml;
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

    _testRoot =
        Directory.systemTemp.createTempSync('miru_kanxue_automation_');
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

  test('Kanxue extension script metadata parses correctly', () {
    final script = File(projectScriptPath).readAsStringSync();
    final ext = ExtensionUtils.parseExtension(script);

    expect(ext.name, 'Kanxue Login & Search Demo (看雪论坛免登搜索)');
    expect(ext.version, 'v0.1.0');
    expect(ext.author, 'MiruDev');
    expect(ext.lang, 'all');
    expect(ext.license, 'MIT');
    expect(ext.icon, 'https://bbs.kanxue.com/view/img/favicon.ico');
    expect(ext.package, 'demo.kanxue.login');
    expect(ext.type, ExtensionType.fikushon);
    expect(ext.webSite, 'https://bbs.kanxue.com');
    expect(ext.description, isNotEmpty);
    expect(ext.description, contains('search-{kw}.htm'));
  });

  test('deployed Kanxue extension copy is up to date and identical', () {
    final source = File(projectScriptPath).readAsStringSync();
    final deployed = File(deployedScriptPath);

    expect(
      deployed.existsSync(),
      isTrue,
      reason: 'Missing deployed copy: $deployedScriptPath',
    );
    expect(deployed.readAsStringSync(), source);
  });

  test('MiruRequest cookie storage and persistence share login token', () async {
    const loginUrl = 'https://www.kanxue.com/';
    const baseUrl = 'https://bbs.kanxue.com/';
    const searchPageUrl =
        'https://bbs.kanxue.com/search-android-reverse.htm';
    const loginCookies =
        'token=abc123; sessionid=xyz789; expires=Wed, 21 Oct 2026 07:28:00 GMT; HttpOnly';

    await MiruRequest.cleanCookie(loginUrl);
    await MiruRequest.cleanCookie(baseUrl);

    // Simulate the token/session capture performed by the login container.
    await MiruRequest.setCookie(loginCookies, loginUrl);
    final captured = await MiruRequest.getCookie(loginUrl);
    expect(captured, contains('token=abc123'));
    expect(captured, contains('sessionid=xyz789'));
    // Set-Cookie attributes must not be persisted as standalone cookies.
    expect(captured, isNot(contains('expires=')));
    expect(captured, isNot(contains('Max-Age=')));
    expect(captured, isNot(contains('Secure=')));

    // Miru persists login cookies against the extension base site so they are
    // shared with every page under bbs.kanxue.com.
    await MiruRequest.setCookie(captured, baseUrl);
    final shared = await MiruRequest.getCookie(baseUrl);
    expect(shared, contains('token=abc123'));
    expect(shared, contains('sessionid=xyz789'));

    // A search page on the same domain receives the same login cookies.
    final onSearchPage = await MiruRequest.getCookie(searchPageUrl);
    expect(onSearchPage, contains('token=abc123'));
    expect(onSearchPage, contains('sessionid=xyz789'));

    // The cookies were persisted to the on-disk jar, not just kept in memory.
    final cookieRoot = Directory('${MiruDirectory.getDirectory}/.cookies');
    expect(cookieRoot.existsSync(), isTrue);
    final persistedFiles = cookieRoot
        .listSync(recursive: true)
        .whereType<File>()
        .toList();
    expect(persistedFiles, isNotEmpty);
  });

  test('Kanxue search URL builder and thread result HTML extraction', () async {
    final script = File(projectScriptPath).readAsStringSync();
    final runtime = _createRuntime(script);
    addTearDown(runtime.dispose);

    const sampleSearchHtml = '''
<html>
  <body>
    <div class="search-list">
      <div class="search-item">
        <h3><a href="https://bbs.kanxue.com/thread-278321.htm">安卓逆向入门实战</a></h3>
        <span class="replies">12 回复</span>
      </div>
      <div class="search-item">
        <h3><a href="thread-278322.htm">看雪 &amp; CTF 挑战题解</a></h3>
        <span class="replies">5回复</span>
      </div>
      <div class="search-item">
        <h3><a href="/thread-278323.htm"><span class="highlight">软件</span>逆向基础</a></h3>
        <span class="time">2026-11-07</span>
      </div>
    </div>
  </body>
</html>
''';

    runtime.evaluate('''
      var kanxueSearchResult = null;
      var kanxueSearchError = null;
      var kanxueInstance = new DemoKanxueLogin();
      kanxueInstance.requestHtml = ${jsonEncode(sampleSearchHtml)};
      kanxueInstance.flag = '';
      kanxueInstance.search('看雪论坛', 1, null)
        .then(function (r) { kanxueSearchResult = JSON.stringify(r); })
        .catch(function (e) { kanxueSearchError = String(e); });
    ''');

    final resultJson = await _awaitJsResult(
      runtime,
      resultVar: 'kanxueSearchResult',
      errorVar: 'kanxueSearchError',
    );
    final items = (jsonDecode(resultJson as String) as List)
        .cast<Map<String, dynamic>>();

    expect(items, isNotEmpty);
    expect(items.length, greaterThanOrEqualTo(3));

    final first = items[0];
    expect(first['title'], '安卓逆向入门实战');
    expect(first['url'], 'https://bbs.kanxue.com/thread-278321.htm');
    expect(first['update'], '12 回复');
    expect(first['cover'], 'https://bbs.kanxue.com/view/img/favicon.ico');

    final second = items[1];
    expect(second['title'], '看雪 & CTF 挑战题解');
    expect(second['url'], 'https://bbs.kanxue.com/thread-278322.htm');
    expect(second['update'], '5 回复');

    final third = items[2];
    expect(third['title'], '软件逆向基础');
    expect(third['url'], 'https://bbs.kanxue.com/thread-278323.htm');
    expect(third['update'], '看雪论坛搜索结果');

    // The search URL was built with encodeURIComponent and passed to request.
    expect(
      runtime.evaluate('kanxueInstance.lastRequestUrl').rawResult,
      'https://bbs.kanxue.com/search-%E7%9C%8B%E9%9B%AA%E8%AE%BA%E5%9D%9B.htm',
    );

    // First-time login invoked the built-in login container and recorded the
    // captured cookie flag for later session reuse.
    expect(
      runtime.evaluate('kanxueInstance.lastLoginUrl').rawResult,
      'https://www.kanxue.com/',
    );
    expect(
      runtime.evaluate('kanxueInstance.registeredKey').rawResult,
      'kanxue_login_cookie_saved',
    );
    expect(runtime.evaluate('kanxueInstance.registeredValue').rawResult, 'true');
  });

  test('Kanxue watch response contains required title and content', () async {
    final script = File(projectScriptPath).readAsStringSync();
    final runtime = _createRuntime(script);
    addTearDown(runtime.dispose);

    const sampleThreadHtml = '''
<html>
  <head><title>安卓逆向入门实战 - 看雪论坛</title></head>
  <body>
    <h1>安卓逆向入门实战</h1>
    <div class="post-content">
      <p>这是主帖的第一段正文。</p>
      <p>第二段介绍 &amp; 演示工具。</p>
      <p></p>
    </div>
  </body>
</html>
''';

    runtime.evaluate('''
      var kanxueWatchResult = null;
      var kanxueWatchError = null;
      var kanxueInstance = new DemoKanxueLogin();
      kanxueInstance.requestHtml = ${jsonEncode(sampleThreadHtml)};
      kanxueInstance.watch('https://bbs.kanxue.com/thread-278321.htm#popup_builtin')
        .then(function (r) { kanxueWatchResult = JSON.stringify(r); })
        .catch(function (e) { kanxueWatchError = String(e); });
    ''');

    final resultJson = await _awaitJsResult(
      runtime,
      resultVar: 'kanxueWatchResult',
      errorVar: 'kanxueWatchError',
    );
    final result =
        jsonDecode(resultJson as String) as Map<String, dynamic>;

    expect(result['title'], '安卓逆向入门实战 - 看雪论坛');
    expect(result['url'], 'https://bbs.kanxue.com/thread-278321.htm');
    expect(result['type'], 'fikushon');
    expect(result['content'], isA<List<dynamic>>());

    final content = (result['content'] as List).cast<String>();
    expect(content, isNotEmpty);
    expect(content.join('\n'), contains('这是主帖的第一段正文。'));
    expect(content.join('\n'), contains('第二段介绍 & 演示工具。'));

    // The popup_builtin marker opened the built-in browser with the
    // pre-synchronized cookies (external: false), without another login.
    expect(
      runtime.evaluate('kanxueInstance.lastBrowserUrl').rawResult,
      'https://bbs.kanxue.com/thread-278321.htm',
    );
    final browserOptions = jsonDecode(
      runtime
          .evaluate('JSON.stringify(kanxueInstance.lastBrowserOptions)')
          .rawResult as String,
    ) as Map<String, dynamic>;
    expect(browserOptions['external'], isFalse);

    // The fallback path still returns a non-null title and a valid content
    // list when the network/HTML extraction fails.
    runtime.evaluate('''
      kanxueWatchResult = null;
      kanxueWatchError = null;
      kanxueInstance.watch('https://bbs.kanxue.com/thread-empty.htm')
        .then(function (r) { kanxueWatchResult = JSON.stringify(r); })
        .catch(function (e) { kanxueWatchError = String(e); });
    ''');

    final fallbackJson = await _awaitJsResult(
      runtime,
      resultVar: 'kanxueWatchResult',
      errorVar: 'kanxueWatchError',
    );
    final fallback =
        jsonDecode(fallbackJson as String) as Map<String, dynamic>;

    expect(fallback['title'], isNotNull);
    expect(fallback['title'], '看雪论坛帖子');
    expect(fallback['url'], 'https://bbs.kanxue.com/thread-empty.htm');
    expect(fallback['type'], 'fikushon');
    expect(fallback['content'], isA<List<dynamic>>());
    expect((fallback['content'] as List).cast<String>(), isNotEmpty);
  });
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
  return script.replaceFirst(pattern, 'class DemoKanxueLogin extends Extension');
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
    final pubCache =
        Directory('$localAppData/Pub/Cache/hosted/pub.dev');
    if (pubCache.existsSync()) {
      for (final entity in pubCache.listSync()) {
        if (entity is Directory &&
            entity.uri.pathSegments.last.startsWith('flutter_js-')) {
          candidates.add(
            '${entity.path}/windows/shared/quickjs_c_bridge.dll',
          );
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
