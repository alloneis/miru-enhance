import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:get/get.dart';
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

  Future<String> extractCookies() async {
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
        await MiruRequest.setCookie(cookieStr, targetUrl);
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
            child: InAppWebView(
              initialUrlRequest: URLRequest(
                url: WebUri(widget.initialUrl),
              ),
              initialSettings: InAppWebViewSettings(
                userAgent: MiruStorage.getUASetting(),
                javaScriptEnabled: true,
                cacheEnabled: true,
                thirdPartyCookiesEnabled: true,
              ),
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
