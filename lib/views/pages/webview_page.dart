import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:miru_app/data/services/browser_web_view_service.dart';
import 'package:miru_app/data/services/extension_service.dart';
import 'package:miru_app/utils/extension.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/request.dart';

class WebViewPage extends StatefulWidget {
  const WebViewPage({
    super.key,
    required this.extensionRuntime,
    required this.url,
  });
  final ExtensionService extensionRuntime;
  final String url;

  @override
  State<WebViewPage> createState() => _WebViewPageState();
}

class _WebViewPageState extends State<WebViewPage> {
  late final String url = ExtensionUtils.resolveUrl(
    widget.extensionRuntime.extension.webSite,
    widget.url,
  );
  late String currentUrl = url;
  double progress = 0;
  InAppWebViewController? _controller;

  Future<void> _syncCookies(String targetUrl) async {
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(targetUrl),
      );
      if (cookies.isEmpty) {
        return;
      }
      final cookieString =
          cookies.map((e) => '${e.name}=${e.value}').join('; ');
      await MiruRequest.setCookie(cookieString, targetUrl);
      final baseSite = widget.extensionRuntime.extension.webSite;
      if (baseSite.isNotEmpty) {
        await widget.extensionRuntime.setCookie(cookieString);
      }
    } catch (e) {
      debugPrint('WebViewPage cookie sync error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          currentUrl,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => _controller?.reload(),
          ),
        ],
      ),
      body: Column(
        children: [
          if (progress < 1.0) LinearProgressIndicator(value: progress),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(
                url: WebUri(url),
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
                _controller = controller;
              },
              onProgressChanged: (controller, p) {
                if (mounted) {
                  setState(() {
                    progress = p / 100;
                  });
                }
              },
              onLoadStart: (controller, loadedUri) {
                if (loadedUri != null && mounted) {
                  setState(() {
                    currentUrl = loadedUri.toString();
                  });
                }
              },
              onLoadStop: (controller, loadedUri) async {
                final resolved = loadedUri?.toString() ?? currentUrl;
                if (mounted) {
                  setState(() {
                    currentUrl = resolved;
                  });
                }
                await _syncCookies(resolved);
              },
            ),
          ),
        ],
      ),
    );
  }
}
