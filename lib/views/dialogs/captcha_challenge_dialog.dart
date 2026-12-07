import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:miru_app/data/services/browser_web_view_service.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/request.dart';

class CaptchaChallengeResult {
  final bool success;
  final String cookies;
  final String? token;
  final String finalUrl;

  CaptchaChallengeResult({
    required this.success,
    required this.cookies,
    this.token,
    required this.finalUrl,
  });
}

class CaptchaChallengeDialog extends StatefulWidget {
  const CaptchaChallengeDialog({
    super.key,
    required this.challengeUrl,
    required this.title,
    this.finishUrlKeyword,
    this.baseSite,
  });

  final String challengeUrl;
  final String title;
  final String? finishUrlKeyword;
  final String? baseSite;

  static Future<CaptchaChallengeResult?> show(
    BuildContext context, {
    required String challengeUrl,
    String title = 'Captcha Verification',
    String? finishUrlKeyword,
    String? baseSite,
  }) {
    if (Platform.isWindows) {
      return BrowserWebViewService.instance.solveCaptcha(
        context,
        url: challengeUrl,
        title: title,
        finishUrlKeyword: finishUrlKeyword,
        baseSite: baseSite,
      );
    }
    return showDialog<CaptchaChallengeResult>(
      context: context,
      barrierDismissible: false,
      builder: (context) => CaptchaChallengeDialog(
        challengeUrl: challengeUrl,
        title: title,
        finishUrlKeyword: finishUrlKeyword,
        baseSite: baseSite,
      ),
    );
  }

  @override
  State<CaptchaChallengeDialog> createState() => _CaptchaChallengeDialogState();
}

class _CaptchaChallengeDialogState extends State<CaptchaChallengeDialog> {
  InAppWebViewController? webViewController;
  late String currentUrl = widget.challengeUrl;
  double progress = 0;

  Future<String> _extractCookies() async {
    final cookies = await CookieManager.instance().getCookies(
      url: WebUri(currentUrl),
    );
    return cookies.map((cookie) => '${cookie.name}=${cookie.value}').join('; ');
  }

  Future<void> _completeVerification(bool success) async {
    final cookieStr = await _extractCookies();
    if (cookieStr.isNotEmpty) {
      try {
        await MiruRequest.setCookie(cookieStr, currentUrl);
        final base = widget.baseSite;
        if (base != null && base.isNotEmpty && base != currentUrl) {
          await MiruRequest.setCookie(cookieStr, base);
        }
      } catch (e) {
        MiruLog.e('Failed to save captcha cookies: $e');
      }
    }
    if (!mounted) return;
    Navigator.of(context).pop(
      CaptchaChallengeResult(
        success: success,
        cookies: cookieStr,
        finalUrl: currentUrl,
      ),
    );
  }

  Future<void> _close() async {
    final cookieStr = await _extractCookies();
    if (!mounted) return;
    Navigator.of(context).pop(
      CaptchaChallengeResult(
        success: false,
        cookies: cookieStr,
        finalUrl: currentUrl,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.of(context).size;
    final isCompact = screenSize.width < 520;
    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: isCompact ? 12 : 24,
        vertical: isCompact ? 16 : 24,
      ),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: 900,
          maxHeight: 680,
        ),
        child: SizedBox(
          width: isCompact ? screenSize.width * 0.94 : screenSize.width * 0.82,
          height:
              isCompact ? screenSize.height * 0.82 : screenSize.height * 0.80,
          child: Column(
            children: [
              _buildTitleBar(context, isCompact: isCompact),
              if (progress < 1.0) LinearProgressIndicator(value: progress),
              Expanded(
                child: InAppWebView(
                  initialUrlRequest: URLRequest(
                    url: WebUri(widget.challengeUrl),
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
                    if (mounted) {
                      setState(() {
                        this.progress = progress / 100;
                      });
                    }
                  },
                  onLoadStop: (controller, url) async {
                    if (url != null && mounted) {
                      setState(() {
                        currentUrl = url.toString();
                      });
                    }
                    // An empty finish keyword must not auto-complete on the
                    // initial load; the user taps "Verification Completed"
                    // once the challenge has been solved.
                    final keyword = widget.finishUrlKeyword;
                    if (keyword != null &&
                        keyword.isNotEmpty &&
                        currentUrl.contains(keyword)) {
                      await _completeVerification(true);
                    }
                  },
                  onUpdateVisitedHistory: (controller, url, isReload) {
                    if (url != null && mounted) {
                      setState(() {
                        currentUrl = url.toString();
                      });
                    }
                  },
                ),
              ),
              if (isCompact)
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () => _completeVerification(true),
                      icon: const Icon(Icons.verified_outlined),
                      label: const Text('Verification Completed'),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTitleBar(BuildContext context, {required bool isCompact}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () async {
              await webViewController?.reload();
            },
          ),
          IconButton(
            tooltip: 'Close',
            icon: const Icon(Icons.close),
            onPressed: _close,
          ),
          if (!isCompact) ...[
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: () => _completeVerification(true),
              icon: const Icon(Icons.verified_outlined),
              label: const Text('Verification Completed'),
            ),
          ],
        ],
      ),
    );
  }
}
