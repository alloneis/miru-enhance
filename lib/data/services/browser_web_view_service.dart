import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/request.dart';
import 'package:miru_app/views/dialogs/captcha_challenge_dialog.dart';
import 'package:miru_app/views/pages/auth_webview_page.dart';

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

  Future<BrowserRenderResult> renderPage(
    String url, {
    Duration timeout = const Duration(seconds: 15),
    String? waitForSelector,
    String? evaluateJs,
    Map<String, String>? headers,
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

    final completer = Completer<BrowserRenderResult>();
    final headlessWebView = HeadlessInAppWebView(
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

    try {
      await headlessWebView.run();
    } catch (e) {
      MiruLog.e('Failed to start headless web view for $url: $e');
      await _safeDispose(headlessWebView);
      return BrowserRenderResult(
        success: false,
        html: '',
        cookies: '',
        currentUrl: url,
        error: e.toString(),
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
      return BrowserRenderResult(
        success: false,
        html: '',
        cookies: '',
        currentUrl: url,
        error: e.toString(),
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

  Future<void> _safeDispose(HeadlessInAppWebView headlessWebView) async {
    try {
      await headlessWebView.dispose();
    } catch (e) {
      MiruLog.e('Failed to dispose headless web view: $e');
    }
  }

  Future<CaptchaChallengeResult?> solveCaptcha(
    BuildContext context, {
    required String url,
    String title = 'Captcha Verification',
    String? finishUrlKeyword,
    String? baseSite,
  }) {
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
    return await Get.to<String>(
      () => AuthWebViewPage(
        initialUrl: url,
        title: title,
        package: package,
        baseSite: baseSite,
      ),
    );
  }
}
