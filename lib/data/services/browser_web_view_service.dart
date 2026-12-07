import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_windows_webview/flutter_windows_webview.dart';
import 'package:get/get.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/node_bridge.dart';
import 'package:miru_app/utils/request.dart';
import 'package:miru_app/views/dialogs/captcha_challenge_dialog.dart';
import 'package:miru_app/views/pages/auth_webview_page.dart';
import 'package:url_launcher/url_launcher.dart';

class BrowserRenderResult {
  final bool success;
  final String html;
  final String cookies;
  final String currentUrl;
  final dynamic jsResult;
  final String? error;

  const BrowserRenderResult({
    required this.success,
    required this.html,
    required this.cookies,
    required this.currentUrl,
    this.jsResult,
    this.error,
  });

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'success': success,
      'html': html,
      'cookies': cookies,
      'currentUrl': currentUrl,
      'jsResult': jsResult,
      'error': error,
    };
  }
}

class BrowserWebViewService {
  BrowserWebViewService._();

  static final BrowserWebViewService instance = BrowserWebViewService._();

  static const String stealthScript = '''
Object.defineProperty(navigator, 'webdriver', { get: () => undefined });
window.chrome = { runtime: {}, app: {} };
if (!navigator.plugins || navigator.plugins.length === 0) {
  Object.defineProperty(navigator, 'plugins', { get: () => [1, 2, 3, 4, 5] });
}
if (!navigator.languages || navigator.languages.length === 0) {
  Object.defineProperty(navigator, 'languages', { get: () => ['zh-CN', 'zh', 'en'] });
}
''';

  /// Whether the headless `flutter_inappwebview` implementation can be used.
  ///
  /// Windows has no `flutter_inappwebview` platform implementation, so every
  /// browser entry point must route through the desktop WebView2/Dio path.
  static bool get _hasInAppWebViewPlatform =>
      !Platform.isWindows && InAppWebViewPlatform.instance != null;

  Future<BrowserRenderResult> renderPage(
    String url, {
    Duration timeout = const Duration(seconds: 15),
    String? waitForSelector,
    String? evaluateJs,
    Map<String, String>? headers,
    bool useNodeBridge = true,
  }) async {
    if (url.trim().isEmpty) {
      return BrowserRenderResult(
        success: false,
        html: '',
        cookies: '',
        currentUrl: url,
        error: 'Browser render URL is empty',
      );
    }

    if (!_hasInAppWebViewPlatform) {
      return _renderPageWindows(
        url,
        timeout: timeout,
        waitForSelector: waitForSelector,
        evaluateJs: evaluateJs,
        headers: headers,
        useNodeBridge: useNodeBridge,
      );
    }

    final completer = Completer<BrowserRenderResult>();
    final HeadlessInAppWebView headlessWebView;
    try {
      headlessWebView = HeadlessInAppWebView(
        initialSize: const Size(1280, 800),
        initialUrlRequest: URLRequest(
          url: WebUri(url),
          headers: headers,
        ),
        initialSettings: InAppWebViewSettings(
          userAgent: MiruStorage.getUASetting(),
          javaScriptEnabled: true,
          domStorageEnabled: true,
          databaseEnabled: true,
        ),
        initialUserScripts: UnmodifiableListView<UserScript>([
          UserScript(
            source: stealthScript,
            injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          ),
        ]),
        onLoadStop: (controller, currentWebUri) async {
          if (completer.isCompleted) {
            return;
          }
          try {
            if (waitForSelector != null && waitForSelector.isNotEmpty) {
              await _waitForSelector(controller, waitForSelector, timeout);
            } else {
              await Future<void>.delayed(const Duration(milliseconds: 500));
            }
            if (completer.isCompleted) {
              return;
            }
            final result = await _extractResult(
              controller: controller,
              currentWebUri: currentWebUri,
              originalUrl: url,
              evaluateJs: evaluateJs,
            );
            if (!completer.isCompleted) {
              completer.complete(result);
            }
          } catch (e) {
            MiruLog.e('Failed to extract browser render result for $url: $e');
            if (!completer.isCompleted) {
              completer.complete(
                BrowserRenderResult(
                  success: false,
                  html: '',
                  cookies: '',
                  currentUrl: currentWebUri?.toString() ?? url,
                  error: e.toString(),
                ),
              );
            }
          }
        },
        onReceivedError: (controller, request, error) {
          if (request.isForMainFrame == false || completer.isCompleted) {
            return;
          }
          MiruLog.e(
            'Failed to load $url: ${error.description} (${error.type})',
          );
          completer.complete(
            BrowserRenderResult(
              success: false,
              html: '',
              cookies: '',
              currentUrl: request.url.toString(),
              error: error.description,
            ),
          );
        },
      );
    } catch (e) {
      MiruLog.e('Failed to create headless web view for $url: $e');
      return _renderPageWindows(
        url,
        timeout: timeout,
        waitForSelector: waitForSelector,
        evaluateJs: evaluateJs,
        headers: headers,
        useNodeBridge: useNodeBridge,
      );
    }

    try {
      await headlessWebView.run();
    } catch (e) {
      MiruLog.e('Failed to start headless web view for $url: $e');
      await _safeDispose(headlessWebView);
      return _renderPageWindows(
        url,
        timeout: timeout,
        waitForSelector: waitForSelector,
        evaluateJs: evaluateJs,
        headers: headers,
        useNodeBridge: useNodeBridge,
      );
    }

    try {
      final result = await completer.future.timeout(timeout);
      await _safeDispose(headlessWebView);
      return result;
    } on TimeoutException {
      MiruLog.e(
        'Browser render timed out for $url after ${timeout.inMilliseconds}ms',
      );
      await _safeDispose(headlessWebView);
      return BrowserRenderResult(
        success: false,
        html: '',
        cookies: '',
        currentUrl: url,
        error: 'Browser render timed out after ${timeout.inMilliseconds}ms',
      );
    } catch (e) {
      MiruLog.e('Browser render failed for $url: $e');
      await _safeDispose(headlessWebView);
      return _renderPageWindows(
        url,
        timeout: timeout,
        waitForSelector: waitForSelector,
        evaluateJs: evaluateJs,
        headers: headers,
      );
    }
  }

  Future<void> _waitForSelector(
    InAppWebViewController controller,
    String selector,
    Duration timeout,
  ) async {
    final deadline = DateTime.now().add(timeout);
    while (!DateTime.now().isAfter(deadline)) {
      final dynamic found = await controller.evaluateJavascript(
        source: 'Boolean(document.querySelector(${jsonEncode(selector)}))',
      );
      if (found == true) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  Future<BrowserRenderResult> _extractResult({
    required InAppWebViewController controller,
    required WebUri? currentWebUri,
    required String originalUrl,
    String? evaluateJs,
  }) async {
    final currentUrl = currentWebUri?.toString() ?? originalUrl;

    final dynamic htmlValue = await controller.evaluateJavascript(
      source: 'document.documentElement.outerHTML',
    );
    final html = htmlValue?.toString() ?? '';

    dynamic jsResult;
    if (evaluateJs != null && evaluateJs.isNotEmpty) {
      try {
        jsResult = await controller.evaluateJavascript(source: evaluateJs);
      } catch (e) {
        MiruLog.e('Failed to evaluate JavaScript on $currentUrl: $e');
      }
    }

    var cookies = '';
    try {
      final cookieList = await CookieManager.instance().getCookies(
        url: currentWebUri ?? WebUri(originalUrl),
      );
      cookies = cookieList
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
    } catch (e) {
      MiruLog.e('Failed to extract cookies from $currentUrl: $e');
    }

    if (cookies.isNotEmpty) {
      try {
        await MiruRequest.setCookie(cookies, currentUrl);
      } catch (e) {
        MiruLog.e('Failed to sync cookies for $currentUrl: $e');
      }
    }

    return BrowserRenderResult(
      success: true,
      html: html,
      cookies: cookies,
      currentUrl: currentUrl,
      jsResult: jsResult,
    );
  }

  Future<BrowserRenderResult> _renderPageWindows(
    String url, {
    Duration timeout = const Duration(seconds: 15),
    String? waitForSelector,
    String? evaluateJs,
    Map<String, String>? headers,
    bool useNodeBridge = true,
  }) async {
    // Prefer the Node sidecar's real-browser (Puppeteer) renderer so that
    // `waitForSelector` and `evaluateJs` are actually honoured on Windows.
    // Fall back to the plain Dio request only when the bridge is unavailable
    // or reports a failure.
    if (useNodeBridge) {
      final nodeResult = await _tryNodeRender(
        url,
        timeout: timeout,
        waitForSelector: waitForSelector,
        evaluateJs: evaluateJs,
        headers: headers,
      );
      if (nodeResult != null) {
        return nodeResult;
      }
    }

    try {
      final defaultUa = MiruStorage.getUASetting();
      final reqHeaders = <String, dynamic>{
        'User-Agent': defaultUa,
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
        'Sec-Ch-Ua':
            '"Not A(Brand";v="99", "Chromium";v="120", "Google Chrome";v="120"',
        'Sec-Ch-Ua-Mobile': '?0',
        'Sec-Ch-Ua-Platform': '"Windows"',
        'Sec-Fetch-Dest': 'document',
        'Sec-Fetch-Mode': 'navigate',
        'Sec-Fetch-Site': 'none',
        'Sec-Fetch-User': '?1',
        'Upgrade-Insecure-Requests': '1',
      };
      if (headers != null) {
        reqHeaders.addAll(headers);
      }

      final existingCookies = await MiruRequest.getCookie(url);
      if (existingCookies.isNotEmpty) {
        reqHeaders['Cookie'] = existingCookies;
      }

      final res = await dio.get<String>(
        url,
        options: Options(
          headers: reqHeaders,
          responseType: ResponseType.plain,
          sendTimeout: timeout,
          receiveTimeout: timeout,
        ),
      );

      final cookies = await MiruRequest.getCookie(url);
      return BrowserRenderResult(
        success: true,
        html: res.data ?? '',
        cookies: cookies,
        currentUrl: res.realUri.toString(),
      );
    } on DioException catch (e) {
      MiruLog.e('Browser render Windows request failed for $url: $e');
      final cookies = await MiruRequest.getCookie(url);
      return BrowserRenderResult(
        success: false,
        html: e.response?.data?.toString() ?? '',
        cookies: cookies,
        currentUrl: e.requestOptions.uri.toString(),
        error: e.message ?? e.toString(),
      );
    } catch (e) {
      MiruLog.e('Browser render Windows error for $url: $e');
      return BrowserRenderResult(
        success: false,
        html: '',
        cookies: '',
        currentUrl: url,
        error: e.toString(),
      );
    }
  }

  Future<BrowserRenderResult?> _tryNodeRender(
    String url, {
    required Duration timeout,
    String? waitForSelector,
    String? evaluateJs,
    Map<String, String>? headers,
  }) async {
    try {
      final result = await NodeBridge.instance.call(
        'browser.render',
        <String, dynamic>{
          'url': url,
          'timeoutMs': timeout.inMilliseconds,
          if (waitForSelector != null && waitForSelector.isNotEmpty)
            'waitForSelector': waitForSelector,
          if (evaluateJs != null && evaluateJs.isNotEmpty)
            'evaluateJs': evaluateJs,
          if (headers != null && headers.isNotEmpty) 'headers': headers,
          'userAgent': MiruStorage.getUASetting(),
        },
        timeout: timeout + const Duration(seconds: 10),
      );
      if (result is! Map) {
        MiruLog.w(
          'NodeBridge browser.render returned an unexpected result '
          'for $url: $result',
        );
        return null;
      }

      final resultMap = Map<String, dynamic>.from(result);
      if (resultMap['success'] != true) {
        MiruLog.w(
          'NodeBridge browser.render failed for $url: '
          '${resultMap['error']}',
        );
        return null;
      }

      final html = resultMap['html']?.toString() ?? '';
      final cookies = resultMap['cookies']?.toString() ?? '';
      final currentUrl = resultMap['currentUrl']?.toString() ?? url;
      if (cookies.isNotEmpty) {
        try {
          await MiruRequest.setCookie(cookies, currentUrl);
        } catch (e) {
          MiruLog.e('Failed to sync browser cookies for $currentUrl: $e');
        }
      }
      return BrowserRenderResult(
        success: true,
        html: html,
        cookies: cookies,
        currentUrl: currentUrl,
        jsResult: resultMap['jsResult'],
      );
    } on Exception catch (e) {
      MiruLog.w('NodeBridge browser.render unavailable for $url: $e');
      return null;
    }
  }

  Future<void> _safeDispose(HeadlessInAppWebView headlessWebView) async {
    try {
      await headlessWebView.dispose();
    } catch (e) {
      MiruLog.e('Failed to dispose headless web view: $e');
    }
  }

  /// Releases the standalone WebView2 window used by the desktop login and
  /// captcha flows. Closing is best-effort because the user may already have
  /// dismissed the window manually.
  void _closeWindowsWebview(FlutterWindowsWebview webview) {
    unawaited(
      webview.close().then<void>(
        (_) {},
        onError: (Object error) {
          MiruLog.w('Failed to close WebView2 window: $error');
        },
      ),
    );
  }

  Future<CaptchaChallengeResult?> solveCaptcha(
    BuildContext? context, {
    required String url,
    String title = 'Captcha Verification',
    String? finishUrlKeyword,
    String? baseSite,
  }) async {
    if (Platform.isWindows) {
      final completer = Completer<CaptchaChallengeResult?>();
      final webview = FlutterWindowsWebview();
      await webview.setUA(MiruStorage.getUASetting());
      final targetSite = baseSite ?? url;
      // WebView2 reports the initial page load through the same navigation
      // callback. Without a finish keyword the flow must ignore that first
      // navigation and complete only on a later, user-triggered verification
      // redirect; otherwise verification would finish before the user ever
      // gets a chance to solve the challenge.
      var sawInitialNavigation = false;
      webview.launchWebview(
        url,
        WebviewOptions(
          onNavigation: (navUrl) {
            final isInitialNavigation = !sawInitialNavigation;
            sawInitialNavigation = true;
            final keyword = finishUrlKeyword;

            // Never abort/close the WebView when loading Cloudflare challenge workers, iframes, or blobs.
            final isChallengeDomain =
                navUrl.contains('challenges.cloudflare.com') ||
                navUrl.contains('/cdn-cgi/challenge-platform/') ||
                navUrl.startsWith('blob:');

            final shouldFinish = !isChallengeDomain &&
                (keyword != null && keyword.isNotEmpty
                    ? navUrl.contains(keyword)
                    : !isInitialNavigation);
            if (shouldFinish && !completer.isCompleted) {
              webview.getCookies(navUrl).then((cookieMap) async {
                final cookieStr = cookieMap.entries
                    .map((e) => '${e.key}=${e.value}')
                    .join('; ');
                if (cookieStr.isNotEmpty) {
                  await MiruRequest.setCookie(cookieStr, targetSite);
                }
                _closeWindowsWebview(webview);
                if (!completer.isCompleted) {
                  completer.complete(
                    CaptchaChallengeResult(
                      success: true,
                      cookies: cookieStr,
                      finalUrl: navUrl,
                    ),
                  );
                }
              }).catchError((Object error) {
                MiruLog.w(
                  'Failed to extract captcha cookies from $navUrl: $error',
                );
                _closeWindowsWebview(webview);
                if (!completer.isCompleted) {
                  completer.complete(
                    CaptchaChallengeResult(
                      success: true,
                      cookies: '',
                      finalUrl: navUrl,
                    ),
                  );
                }
              });
            }
            return false;
          },
        ),
      );
      try {
        return await completer.future.timeout(
          const Duration(seconds: 180),
          onTimeout: () {
            _closeWindowsWebview(webview);
            if (!completer.isCompleted) {
              completer.complete(null);
            }
            return null;
          },
        );
      } catch (e) {
        _closeWindowsWebview(webview);
        if (!completer.isCompleted) {
          completer.complete(null);
        }
        return null;
      }
    }
    if (InAppWebViewPlatform.instance == null) {
      MiruLog.e(
        'solveCaptcha requires an InAppWebView platform implementation',
      );
      return null;
    }
    if (context == null) {
      return null;
    }
    return CaptchaChallengeDialog.show(
      context,
      challengeUrl: url,
      title: title,
      finishUrlKeyword: finishUrlKeyword,
      baseSite: baseSite,
    );
  }

  Future<String?> openLogin(
    BuildContext context, {
    required String url,
    String title = 'Login',
    String? package,
    String? baseSite,
  }) async {
    if (Platform.isWindows) {
      final completer = Completer<String?>();
      final webview = FlutterWindowsWebview();
      await webview.setUA(MiruStorage.getUASetting());
      final targetSite = baseSite ?? url;
      webview.launchWebview(
        url,
        WebviewOptions(
          onNavigation: (navUrl) {
            webview.getCookies(url).then((cookieMap) async {
              final cookieStr = cookieMap.entries
                  .map((e) => '${e.key}=${e.value}')
                  .join('; ');
              if (cookieStr.isNotEmpty) {
                await MiruRequest.setCookie(cookieStr, targetSite);
                _closeWindowsWebview(webview);
                if (!completer.isCompleted) {
                  completer.complete(cookieStr);
                }
              }
            }).catchError((_) {});
            return false;
          },
        ),
      );
      return completer.future.timeout(
        const Duration(minutes: 5),
        onTimeout: () {
          _closeWindowsWebview(webview);
          return null;
        },
      );
    }
    if (InAppWebViewPlatform.instance == null) {
      MiruLog.e(
        'openLogin requires an InAppWebView platform implementation',
      );
      return null;
    }
    return await Get.to<String>(
      () => AuthWebViewPage(
        initialUrl: url,
        title: title,
        package: package,
        baseSite: baseSite,
      ),
    );
  }

  Future<bool> openBrowser(
    BuildContext? context, {
    required String url,
    String title = 'Browser',
    String? package,
    String? baseSite,
    bool external = false,
  }) async {
    if (external) {
      if (Platform.isWindows) {
        const chromePath =
            r"C:\Program Files\Google\Chrome\Application\chrome.exe";
        if (File(chromePath).existsSync()) {
          try {
            await Process.start(chromePath, [url]);
            return true;
          } catch (e) {
            MiruLog.e('Failed to launch Chrome for $url: $e');
          }
        }
        try {
          await Process.start(
            'cmd',
            ['/c', 'start', '', url],
            runInShell: true,
          );
          return true;
        } catch (e) {
          MiruLog.e('Failed to launch default browser for $url: $e');
        }
      }
      final uri = Uri.tryParse(url);
      if (uri != null) {
        return await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
      return false;
    }
    if (!Platform.isWindows && InAppWebViewPlatform.instance == null) {
      MiruLog.w(
        'Built-in web view unavailable; falling back to external browser '
        'for $url',
      );
      final uri = Uri.tryParse(url);
      if (uri != null) {
        try {
          return await launchUrl(uri, mode: LaunchMode.externalApplication);
        } catch (e) {
          MiruLog.e('Failed to launch external browser for $url: $e');
        }
      }
      return false;
    }
    if (Platform.isWindows) {
      final webview = FlutterWindowsWebview();
      await webview.setUA(MiruStorage.getUASetting());
      final targetSite = baseSite ?? url;
      webview.launchWebview(
        url,
        WebviewOptions(
          onNavigation: (navUrl) {
            webview.getCookies(navUrl).then((cookieMap) async {
              final cookieStr = cookieMap.entries
                  .map((e) => '${e.key}=${e.value}')
                  .join('; ');
              if (cookieStr.isNotEmpty) {
                await MiruRequest.setCookie(cookieStr, targetSite);
              }
            }).catchError((_) {});
            return false;
          },
        ),
      );
      return true;
    }
    await Get.to<void>(
      () => AuthWebViewPage(
        initialUrl: url,
        title: title,
        package: package,
        baseSite: baseSite,
      ),
    );
    return true;
  }
}
