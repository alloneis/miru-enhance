import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/utils/extension.dart';

const String projectScriptPath = 'example_scripts/ikanbot.js';
const String deployedScriptPath =
    r'D:\Users\Administrator\Documents\miru\extensions\ikanbot.js';

const String _extensionStub = r'''
class Extension {
  constructor() {
    this.lastRequestUrl = '';
    this.requestHtml = '';
    this.mockRoutes = {};
    this.captchaInvoked = false;
  }
  async load() {}
  async getSetting(key) { return ''; }
  async registerSetting(settings) { return true; }
  async solveCaptcha(url, options) {
    this.captchaInvoked = true;
    return { success: true, cookies: 'cf_clearance=cleared; ipLoc=TW', finalUrl: url };
  }
  async request(url, options) {
    this.lastRequestUrl = url;
    if (this.mockRoutes) {
      for (const key in this.mockRoutes) {
        if (url.indexOf(key) >= 0) {
          return this.mockRoutes[key];
        }
      }
    }
    return this.requestHtml || '';
  }
  async browserRender(url, options) {
    return { success: true, html: this.requestHtml || '', cookies: '', currentUrl: url };
  }
}
''';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    _preloadQuickJsLibrary();
  });

  group('Ikanbot Extension Metadata & Deployment Tests', () {
    test('ikanbot extension metadata parses correctly with bangumi type', () {
      final script = File(projectScriptPath).readAsStringSync();
      final ext = ExtensionUtils.parseExtension(script);

      expect(ext.name, '爱看机器人 (Ikanbot)');
      expect(ext.version, 'v0.1.1');
      expect(ext.author, 'MiruDev');
      expect(ext.lang, 'zh');
      expect(ext.license, 'MIT');
      expect(ext.icon, 'https://www.ikanbot.com/resources/logo.svg');
      expect(ext.package, 'com.ikanbot');
      expect(ext.type, ExtensionType.bangumi);
      expect(ext.webSite, 'https://www.ikanbot.com');
      expect(ext.description, contains('爱看机器人'));
      expect(ext.description, contains('在线播放源解析'));
    });

    test('deployed ikanbot extension copy is identical to project source', () {
      final source = File(projectScriptPath).readAsStringSync();
      final deployed = File(deployedScriptPath);

      expect(
        deployed.existsSync(),
        isTrue,
        reason: 'Missing deployed copy at $deployedScriptPath',
      );
      expect(deployed.readAsStringSync(), source);
    });
  });

  group('Ikanbot Reverse-Engineered Token Algorithm (getTks) Tests', () {
    test('computes exact v_tks matching reverse-engineering project run.js', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      // Input from D:\Users\Administrator\re\myreverseengineeringproject\run.js & kan.ks.html:
      // current_id = '384888', e_token = 'itf95014cdbvd5caf7969koh72c789c8uls4f313d58'
      // Expected v_tks = 'f95014cd5caf796972c789c84f313d58'
      runtime.evaluate('''
        var tokenRes = null;
        try {
          tokenRes = getTks('384888', 'itf95014cdbvd5caf7969koh72c789c8uls4f313d58');
        } catch (e) {
          tokenRes = 'ERROR: ' + e;
        }
      ''');

      final tokenResult = runtime.evaluate('tokenRes').rawResult;
      expect(tokenResult, 'f95014cd5caf796972c789c84f313d58');
    });

    test('handles token calculation edge cases safely', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      runtime.evaluate('''
        var emptyRes1 = getTks('', 'abc');
        var emptyRes2 = getTks('123', 'itf95014cdbvd5caf7969koh72c789c8uls4f313d58');
        var emptyRes3 = getTks(null, null);
      ''');

      expect(runtime.evaluate('emptyRes1').rawResult, '');
      expect(runtime.evaluate('emptyRes2').rawResult, '');
      expect(runtime.evaluate('emptyRes3').rawResult, '');
    });
  });

  group('Ikanbot Search & Parsing Tests', () {
    test('parses search results with media cards correctly', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      const sampleSearchHtml = '''
<!DOCTYPE html>
<html>
<body>
  <div class="container">
    <div class="col-xs-12 col-md-8">
      <div class="media">
        <a class="cover-link" href="/play/384888">
          <img class="cover" data-src="https://img.ikanbot.com/cover/384888.jpg" alt="庆余年 第二季"/>
        </a>
        <div class="media-body">
          <h5 class="media-heading">
            <a href="/play/384888" class="title-text">庆余年 第二季</a>
            <span class="label" style="color: rgb(0, 173, 63);">[28条线路可播放]</span>
          </h5>
          <p>张若昀 李沁 陈道明</p>
        </div>
      </div>
      <div class="media">
        <a class="cover-link" href="/play/123456">
          <img class="cover" data-src="https://img.ikanbot.com/cover/123456.jpg" alt="黑客军团 第一季"/>
        </a>
        <div class="media-body">
          <h5 class="media-heading">
            <a href="/play/123456" class="title-text">黑客军团 第一季</a>
            <span class="label">[15条线路可播放]</span>
          </h5>
        </div>
      </div>
    </div>
  </div>
</body>
</html>
''';

      runtime.evaluate('''
        var searchDone = null;
        var searchErr = null;
        var inst = new IkanbotExtension();
        inst.requestHtml = ${jsonEncode(sampleSearchHtml)};
        inst.search('庆余年', 1, null)
          .then(function(res) { searchDone = JSON.stringify(res); })
          .catch(function(e) { searchErr = String(e); });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'searchDone',
        errorVar: 'searchErr',
      );
      final items = (jsonDecode(resultJson as String) as List)
          .cast<Map<String, dynamic>>();

      expect(items.length, 2);

      final first = items[0];
      expect(first['title'], '庆余年 第二季');
      expect(first['url'], '/play/384888');
      expect(first['cover'], 'https://img.ikanbot.com/cover/384888.jpg');
      expect(first['update'], contains('28条线路可播放'));

      final second = items[1];
      expect(second['title'], '黑客军团 第一季');
      expect(second['url'], '/play/123456');
      expect(second['cover'], 'https://img.ikanbot.com/cover/123456.jpg');
      expect(second['update'], contains('15条线路可播放'));
    });

    test('returns empty or fallback for blank search input', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      runtime.evaluate('''
        var searchBlankDone = null;
        var searchBlankErr = null;
        var inst = new IkanbotExtension();
        inst.search('', 1, null)
          .then(function(res) { searchBlankDone = JSON.stringify(res); })
          .catch(function(e) { searchBlankErr = String(e); });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'searchBlankDone',
        errorVar: 'searchBlankErr',
      );
      final items = (jsonDecode(resultJson as String) as List);
      expect(items, isEmpty);
    });
  });

  group('Ikanbot Detail & ResN API Line Parsing Tests', () {
    test('extracts current_id, e_token, queries getResN and parses multiple lines & episodes', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      const detailHtml = '''
<!DOCTYPE html>
<html>
<head><title>庆余年 第二季-免费在线观看-爱看机器人</title></head>
<body>
  <input type="hidden" id="current_id" value="384888"/>
  <input type="hidden" id="e_token" value="itf95014cdbvd5caf7969koh72c789c8uls4f313d58"/>
  <input type="hidden" id="mtype" value="2"/>
  <h1 id="video_title">庆余年 第二季-免费在线观看</h1>
  <img class="cover" data-src="https://img.ikanbot.com/cover/384888.jpg"/>
  <h3 class="meta">导演: 孙皓</h3>
  <h3 class="meta">主演: 张若昀 / 李沁 / 陈道明</h3>
</body>
</html>
''';

      final apiResponseJson = jsonEncode({
        'state': 1,
        'message': 'success',
        'data': {
          'list': [
            {
              'flag': 'jsm3u8',
              'resData': jsonEncode([
                {
                  'flag': '极速线路',
                  'url':
                      '第01集\$https://vv.jisuzyv.com/play/01.m3u8#第02集\$https://vv.jisuzyv.com/play/02.m3u8',
                },
                {
                  'flag': '量子线路',
                  'url':
                      '第01集\$https://lz.example.com/play/01.m3u8#第02集\$https://lz.example.com/play/02.m3u8#第03集\$https://lz.example.com/play/03.m3u8',
                },
              ]),
            },
          ],
        },
      });

      runtime.evaluate('''
        var detailDone = null;
        var detailErr = null;
        var inst = new IkanbotExtension();
        inst.mockRoutes = {
          '/play/384888': ${jsonEncode(detailHtml)},
          '/api/getResN': ${jsonEncode(apiResponseJson)}
        };
        inst.detail('/play/384888')
          .then(function(res) { detailDone = JSON.stringify(res); })
          .catch(function(e) { detailErr = String(e); });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'detailDone',
        errorVar: 'detailErr',
      );
      final detail =
          jsonDecode(resultJson as String) as Map<String, dynamic>;

      expect(detail['title'], '庆余年 第二季');
      expect(detail['cover'], 'https://img.ikanbot.com/cover/384888.jpg');
      expect(detail['desc'], contains('导演: 孙皓'));
      expect(detail['desc'], contains('主演: 张若昀'));

      final episodes = (detail['episodes'] as List).cast<Map<String, dynamic>>();
      expect(episodes.length, 2);

      // Line 1: 极速线路
      expect(episodes[0]['title'], contains('线路 1 - 极速线路'));
      expect(episodes[0]['title'], contains('2 集'));
      final urls1 = (episodes[0]['urls'] as List).cast<Map<String, dynamic>>();
      expect(urls1.length, 2);
      expect(urls1[0]['name'], '第01集');
      expect(urls1[0]['url'], 'https://vv.jisuzyv.com/play/01.m3u8');
      expect(urls1[1]['name'], '第02集');
      expect(urls1[1]['url'], 'https://vv.jisuzyv.com/play/02.m3u8');

      // Line 2: 量子线路
      expect(episodes[1]['title'], contains('线路 1 - 量子线路'));
      expect(episodes[1]['title'], contains('3 集'));
      final urls2 = (episodes[1]['urls'] as List).cast<Map<String, dynamic>>();
      expect(urls2.length, 3);
      expect(urls2[0]['name'], '第01集');
      expect(urls2[0]['url'], 'https://lz.example.com/play/01.m3u8');
      expect(urls2[2]['name'], '第03集');
      expect(urls2[2]['url'], 'https://lz.example.com/play/03.m3u8');
    });

    test('parses movie resData with newName Mandarin/Cantonese audio tracks correctly', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      const detailHtml = '''
<!DOCTYPE html>
<html>
<head><title>热辣滚烫-免费在线观看-爱看机器人</title></head>
<body>
  <input type="hidden" id="current_id" value="20772177"/>
  <input type="hidden" id="e_token" value="itf95014cdbvd5caf7969koh72c789c8uls4f313d58"/>
  <input type="hidden" id="mtype" value="1"/>
  <h1 id="video_title">热辣滚烫-免费在线观看</h1>
</body>
</html>
''';

      // User's exact JSON resources provided in the prompt
      final apiResponseJson = jsonEncode({
        'state': 1,
        'message': 'success',
        'data': {
          'list': [
            {
              'siteId': 89,
              'id': 20772177,
              'resData':
                  '[{"flag":"tym3u8","url":"HD\$https://tyyszywvod1.com/videos/202602/08/6988813e51e70a99a268d048/eg1ad1/index.m3u8","newName":"国语"}]',
            },
            {
              'siteId': 89,
              'id': 20773558,
              'resData':
                  '[{"flag":"tym3u8","url":"HD\$https://tyyszywvod1.com/videos/202602/09/6988816851e70a99a268d049/0e0933/index.m3u8"}]',
            },
          ],
        },
      });

      runtime.evaluate('''
        var movieDone = null;
        var movieErr = null;
        var inst = new IkanbotExtension();
        inst.mockRoutes = {
          '/play/20772177': ${jsonEncode(detailHtml)},
          '/api/getResN': ${jsonEncode(apiResponseJson)}
        };
        inst.detail('/play/20772177')
          .then(function(res) { movieDone = JSON.stringify(res); })
          .catch(function(e) { movieErr = String(e); });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'movieDone',
        errorVar: 'movieErr',
      );
      final detail = jsonDecode(resultJson as String) as Map<String, dynamic>;

      final episodes = (detail['episodes'] as List).cast<Map<String, dynamic>>();
      expect(episodes.length, 2);

      // Line 1: contains Mandarin track
      expect(episodes[0]['title'], contains('线路 1 - TYM3U8 [国语]'));
      expect(episodes[0]['title'], contains('1 集'));
      final urls1 = (episodes[0]['urls'] as List).cast<Map<String, dynamic>>();
      expect(urls1.length, 1);
      expect(urls1[0]['name'], '国语 (HD)');
      expect(urls1[0]['url'], 'https://tyyszywvod1.com/videos/202602/08/6988813e51e70a99a268d048/eg1ad1/index.m3u8');

      // Line 2: default HD track
      expect(episodes[1]['title'], contains('线路 2 - TYM3U8'));
      expect(episodes[1]['title'], contains('1 集'));
      final urls2 = (episodes[1]['urls'] as List).cast<Map<String, dynamic>>();
      expect(urls2.length, 1);
      expect(urls2[0]['name'], 'HD');
      expect(urls2[0]['url'], 'https://tyyszywvod1.com/videos/202602/09/6988816851e70a99a268d049/0e0933/index.m3u8');
    });

    test('detects Cloudflare shield and invokes solveCaptcha to clear challenge', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      const cfChallengeHtml = '''
<!DOCTYPE html>
<html>
<head><title>Attention Required! | Cloudflare</title></head>
<body>
  <div id="cf-challenge">
    <script src="https://challenges.cloudflare.com/turnstile/v0/api.js"></script>
    <span>Please complete the security check to proceed.</span>
  </div>
</body>
</html>
''';

      const realDetailHtml = '''
<!DOCTYPE html>
<html>
<head><title>庆余年 第二季-免费在线观看</title></head>
<body>
  <input type="hidden" id="current_id" value="384888"/>
  <input type="hidden" id="e_token" value="itf95014cdbvd5caf7969koh72c789c8uls4f313d58"/>
  <input type="hidden" id="mtype" value="2"/>
  <h1 id="video_title">庆余年 第二季</h1>
</body>
</html>
''';

      runtime.evaluate('''
        var cfDone = null;
        var cfErr = null;
        var inst = new IkanbotExtension();
        inst.requestCallCount = 0;
        inst.request = async function(url, options) {
          inst.requestCallCount++;
          if (url.indexOf('/play/384888') >= 0) {
            if (inst.requestCallCount === 1) {
              return ${jsonEncode(cfChallengeHtml)};
            } else {
              return ${jsonEncode(realDetailHtml)};
            }
          }
          if (url.indexOf('/api/getResN') >= 0) {
            return JSON.stringify({ state: 1, data: { list: [] } });
          }
          return '';
        };

        inst.detail('/play/384888')
          .then(function(res) { cfDone = JSON.stringify(res); })
          .catch(function(e) { cfErr = String(e); });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'cfDone',
        errorVar: 'cfErr',
      );
      final detail = jsonDecode(resultJson as String) as Map<String, dynamic>;

      expect(detail['title'], '庆余年 第二季');
      final captchaCalled = runtime.evaluate('inst.captchaInvoked').rawResult;
      expect(captchaCalled, isTrue);
    });

    test('detail provides fallback episode when page has no tokens', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      runtime.evaluate('''
        var detailFallbackDone = null;
        var detailFallbackErr = null;
        var inst = new IkanbotExtension();
        inst.mockRoutes = {
          '/play/unknown': '<html><body><h1>未知影片</h1></body></html>'
        };
        inst.detail('/play/unknown')
          .then(function(res) { detailFallbackDone = JSON.stringify(res); })
          .catch(function(e) { detailFallbackErr = String(e); });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'detailFallbackDone',
        errorVar: 'detailFallbackErr',
      );
      final detail =
          jsonDecode(resultJson as String) as Map<String, dynamic>;

      expect(detail['title'], isNotEmpty);
      final episodes = (detail['episodes'] as List).cast<Map<String, dynamic>>();
      expect(episodes, isNotEmpty);
      expect(episodes[0]['title'], '网页播放');
    });
  });

  group('Ikanbot Watch Tests', () {
    test('identifies HLS m3u8 stream correctly', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      runtime.evaluate('''
        var watchHlsDone = null;
        var watchHlsErr = null;
        var inst = new IkanbotExtension();
        inst.watch('https://vv.jisuzyv.com/play/01.m3u8')
          .then(function(res) { watchHlsDone = JSON.stringify(res); })
          .catch(function(e) { watchHlsErr = String(e); });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'watchHlsDone',
        errorVar: 'watchHlsErr',
      );
      final watchResult =
          jsonDecode(resultJson as String) as Map<String, dynamic>;

      expect(watchResult['type'], 'hls');
      expect(watchResult['url'], 'https://vv.jisuzyv.com/play/01.m3u8');
      expect(watchResult['headers'], isNotNull);
      expect(watchResult['headers']['Referer'], 'https://www.ikanbot.com/');
    });

    test('identifies MP4 stream correctly', () async {
      final script = File(projectScriptPath).readAsStringSync();
      final runtime = _createRuntime(script);
      addTearDown(runtime.dispose);

      runtime.evaluate('''
        var watchMp4Done = null;
        var watchMp4Err = null;
        var inst = new IkanbotExtension();
        inst.watch('https://cdn.example.com/video/sample.mp4')
          .then(function(res) { watchMp4Done = JSON.stringify(res); })
          .catch(function(e) { watchMp4Err = String(e); });
      ''');

      final resultJson = await _awaitJsResult(
        runtime,
        resultVar: 'watchMp4Done',
        errorVar: 'watchMp4Err',
      );
      final watchResult =
          jsonDecode(resultJson as String) as Map<String, dynamic>;

      expect(watchResult['type'], 'mp4');
      expect(watchResult['url'], 'https://cdn.example.com/video/sample.mp4');
      expect(watchResult['headers'], isNotNull);
      expect(watchResult['headers']['Referer'], 'https://www.ikanbot.com/');
    });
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
  return script.replaceFirst(pattern, 'class IkanbotExtension extends Extension');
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
      DynamicLibrary.open(file.absolute.path);
      return;
    }
  }
  fail(
    'quickjs_c_bridge.dll not found; build the Windows runner or restore '
    'the flutter_js package cache before running this test.',
  );
}
