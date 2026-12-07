import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_windows_webview/flutter_windows_webview.dart';
import 'package:get/get.dart';
import 'package:miru_app/data/services/browser_web_view_service.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/request.dart';

class AuthWebViewPage extends StatefulWidget {
  const AuthWebViewPage({
    super.key,
    required this.initialUrl,
    required this.title,
    this.package,
    this.baseSite,
    this.onCookiesSaved,
  });

  final String initialUrl;
  final String title;
  final String? package;
  final String? baseSite;
  final void Function(String cookies)? onCookiesSaved;

  @override
  State<AuthWebViewPage> createState() => _AuthWebViewPageState();
}

class _AuthWebViewPageState extends State<AuthWebViewPage> {
  InAppWebViewController? webViewController;
  late String currentUrl = widget.initialUrl;
  double progress = 0;
  FlutterWindowsWebview? windowsWebview;

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final webview = FlutterWindowsWebview();
        windowsWebview = webview;
        await webview.setUA(MiruStorage.getUASetting());
        webview.launchWebview(
          widget.initialUrl,
          WebviewOptions(
            onNavigation: (url) {
              if (mounted) {
                setState(() {
                  currentUrl = url;
                });
              }
              webview.getCookies(url).then((cookieMap) async {
                final cookieStr = cookieMap.entries
                    .map((e) => '${e.key}=${e.value}')
                    .join('; ');
                if (cookieStr.isNotEmpty) {
                  final target = widget.baseSite ?? url;
                  await MiruRequest.setCookie(cookieStr, target);
                  widget.onCookiesSaved?.call(cookieStr);
                }
              }).catchError((_) {});
              return false;
            },
          ),
        );
      });
    }
  }

  @override
  void dispose() {
    windowsWebview?.close();
    super.dispose();
  }

  Future<String> extractCookies() async {
    if (Platform.isWindows) {
      if (windowsWebview != null) {
        try {
          final cookieMap = await windowsWebview!.getCookies(currentUrl);
          return cookieMap.entries.map((e) => '${e.key}=${e.value}').join('; ');
        } catch (_) {}
      }
      return await MiruRequest.getCookie(currentUrl);
    }
    final cookies = await CookieManager.instance().getCookies(
      url: WebUri(currentUrl),
    );
    return cookies.map((cookie) => '${cookie.name}=${cookie.value}').join('; ');
  }

  Future<void> saveAndComplete() async {
    final cookieStr = await extractCookies();
    if (cookieStr.isNotEmpty) {
      final targetUrl = widget.baseSite ?? currentUrl;
      try {
        await MiruRequest.setCookie(cookieStr, currentUrl);
        if (targetUrl != currentUrl) {
          await MiruRequest.setCookie(cookieStr, targetUrl);
        }
        widget.onCookiesSaved?.call(cookieStr);
      } catch (e) {
        MiruLog.e('Failed to save cookies for $targetUrl: $e');
      }
    }
    Get.back(result: cookieStr);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: 'Back',
          onPressed: () => Get.back(),
        ),
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title),
            Text(
              currentUrl,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: () async {
              await webViewController?.reload();
            },
          ),
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: 'Clear cookies',
            onPressed: () async {
              await CookieManager.instance().deleteAllCookies();
            },
          ),
          IconButton(
            icon: const Icon(Icons.check),
            tooltip: 'Save and Complete',
            onPressed: saveAndComplete,
          ),
        ],
      ),
      body: Column(
        children: [
          if (progress < 1.0)
            LinearProgressIndicator(
              value: progress,
            ),
          Expanded(
            child: Platform.isWindows
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24.0),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.open_in_browser, size: 56, color: Colors.blueAccent),
                          const SizedBox(height: 16),
                          const Text(
                            '已在独立 WebView2 窗口打开目标登录页面',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            currentUrl,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.grey),
                          ),
                          const SizedBox(height: 24),
                          FilledButton.icon(
                            icon: const Icon(Icons.check),
                            label: const Text('完成登录并保存 Cookie'),
                            onPressed: saveAndComplete,
                          ),
                        ],
                      ),
                    ),
                  )
                : InAppWebView(
                    initialUrlRequest: URLRequest(
                      url: WebUri(widget.initialUrl),
                    ),
                    initialSettings: InAppWebViewSettings(
                      userAgent: MiruStorage.getUASetting(),
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      databaseEnabled: true,
                      cacheEnabled: true,
                      thirdPartyCookiesEnabled: true,
                    ),
                    initialUserScripts: UnmodifiableListView<UserScript>([
                      UserScript(
                        source: BrowserWebViewService.stealthScript,
                        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                      ),
                    ]),
                    onWebViewCreated: (controller) {
                      webViewController = controller;
                    },
                    onProgressChanged: (controller, progress) {
                      setState(() {
                        this.progress = progress / 100;
                      });
                    },
                    onLoadStop: (controller, url) async {
                      if (url != null) {
                        setState(() {
                          currentUrl = url.toString();
                        });
                      }
                      await extractCookies();
                    },
                    onUpdateVisitedHistory: (controller, url, isReload) {
                      if (url != null) {
                        setState(() {
                          currentUrl = url.toString();
                        });
                      }
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
