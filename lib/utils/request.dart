import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart';
import 'package:miru_app/utils/miru_directory.dart';
import 'package:miru_app/utils/miru_storage.dart';

late final Dio dio;

class MiruRequest {
  static final _cookieJar = PersistCookieJar(
    ignoreExpires: true,
    storage: FileStorage("${MiruDirectory.getDirectory}/.cookies/"),
  );

  static bool isInitialized = false;

  static Future<void> ensureInitialized() async {
    if (isInitialized) {
      return;
    }
    dio = Dio();
    final cookieManager = CookieManager(_cookieJar);
    dio.interceptors.add(cookieManager);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final userAgent = options.headers['User-Agent'];
          if (userAgent == null || userAgent.toString().isEmpty) {
            try {
              options.headers['User-Agent'] = MiruStorage.getUASetting();
            } catch (_) {
              options.headers['User-Agent'] =
                  'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124.0.0.0 Safari/537.36';
            }
          }
          handler.next(options);
        },
      ),
    );
    refreshProxy();
    isInitialized = true;
  }

  static refreshProxy() {
    String proxy = "DIRECT";
    try {
      final type = MiruStorage.getSetting(SettingKey.proxyType);
      if (type == null || type == "DIRECT") {
        proxy = "DIRECT";
      } else {
        proxy = '$type ${MiruStorage.getSetting(SettingKey.proxy)}';
      }
    } catch (_) {
      proxy = "DIRECT";
    }

    if (!isInitialized) {
      SocksProxy.initProxy(proxy: proxy);
      return;
    }
    SocksProxy.setProxy(proxy);
  }

  static Future<void> cleanCookie(String url) async {
    await _cookieJar.delete(Uri.parse(url));
  }

  static Future<void> setCookie(String cookies, String url) async {
    final uri = Uri.parse(url);
    final cookieList = <Cookie>[];

    for (final part in cookies.split(';')) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) {
        continue;
      }

      final separatorIndex = trimmed.indexOf('=');
      if (separatorIndex <= 0) {
        // Flag-only Set-Cookie attributes such as "HttpOnly" or "Secure"
        // carry no value and are not cookies themselves.
        continue;
      }

      final name = trimmed.substring(0, separatorIndex).trim();
      final value = trimmed.substring(separatorIndex + 1).trim();

      // Ignore Set-Cookie attributes so they are not stored as cookies.
      if (_setCookieAttributes.contains(name.toLowerCase())) {
        continue;
      }

      try {
        cookieList.add(
          Cookie(name, value)
            ..domain = uri.host
            ..path = '/',
        );
      } catch (_) {
        // Skip malformed cookie substrings instead of aborting the save.
      }
    }

    if (cookieList.isNotEmpty) {
      await _cookieJar.saveFromResponse(uri, cookieList);
    }
  }

  static Future<String> getCookie(String url) async {
    final cookies = await _cookieJar.loadForRequest(Uri.parse(url));
    return cookies.map((e) => '${e.name}=${e.value}').join('; ');
  }

  static const Set<String> _setCookieAttributes = {
    'expires',
    'max-age',
    'domain',
    'path',
    'samesite',
    'secure',
    'httponly',
    'priority',
  };
}
